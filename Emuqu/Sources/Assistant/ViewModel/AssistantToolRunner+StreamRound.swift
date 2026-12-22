// One streaming round of the tool-use loop: the prompt audit, draining the
// provider stream, usage accounting and the text policy at the round's end.

import Combine
import Foundation
import os.log
import SwiftUI

extension AssistantToolRunner {
    /// Stream-consumption stage of
    /// `runToolUseLoop`. One provider round-trip: audit-record the
    /// request, open the stream, and consume events until it ends.
    /// Text deltas flow through `buffer`; returns the tool calls the
    /// model requested this round.
    ///
    /// The per-event cancel check is explicit: `for try await` alone does NOT
    /// throw CancellationError on `Task.cancel()` — Apple's AsyncSequence docs
    /// say to iterate manually (or check in the body) if you need early exit.
    /// Without it, the Stop button would wait for the provider's stream to
    /// drain naturally before firing, which can be seconds.
    ///
    /// The closing flush is forced so tail chunks that arrived within the
    /// last 33 ms before the stream completed still land. Without it the user
    /// can lose the final word or two of the response while the throttle
    /// window is still pending.
    ///
    /// That flush is a `defer`, not a trailing statement.
    /// The buffer deliberately withholds an incomplete sentence so the FDA
    /// output perimeter can judge it (see `StreamTextBuffer.takePublishableText`),
    /// which means that on a mid-stream throw — provider error, or the user
    /// pressing Stop — a straight-line flush is never reached and the held
    /// tail is discarded. The user sees a reply that stops one sentence
    /// earlier than the one they were actually sent. `defer` flushes on every
    /// exit path and exactly once; it also covers the cancellation check, which
    /// can throw past a trailing flush.
    ///
    /// A round that produced no text still publishes nothing — `flush` returns
    /// early on an empty buffer — so `handleStreamFailure` still sees an empty
    /// turn to remove when the stream failed before the first delta.
    func consumeStreamRound(
        _ round: RoundContext,
        state: ToolLoopState,
        buffer: StreamTextBuffer
    ) async throws -> [PendingToolCall] {
        let auditID = recordPromptAudit(
            provider: round.provider, model: round.model, outbound: state.outbound,
            systemPrompt: round.systemPrompt, tools: round.tools, toolRounds: state.toolRounds
        )
        let stream = await sendRecordingBody(round, state: state, auditID: auditID)
        var thisRound: [PendingToolCall] = []
        defer { buffer.flush(force: true, thisRoundIsEmpty: thisRound.isEmpty) }
        do {
            try await drain(stream, round: round, state: state, auditID: auditID, buffer: buffer, into: &thisRound)
        } catch {
            recordAuditFailure(error, auditID: auditID)
            throw error
        }
        return thisRound
    }

    /// Every event of one round's stream, through `handle`; throws on
    /// cancellation or a provider error.
    private func drain(
        _ stream: AsyncThrowingStream<AIStreamEvent, Error>,
        round: RoundContext,
        state: ToolLoopState,
        auditID: UUID,
        buffer: StreamTextBuffer,
        into thisRound: inout [PendingToolCall]
    ) async throws {
        for try await event in stream {
            try Task.checkCancellation()
            handle(
                event, provider: round.provider, auditID: auditID,
                budgetExhausted: state.budgetExhausted, buffer: buffer, thisRound: &thisRound
            )
        }
        try Task.checkCancellation()
    }

    /// A round the provider failed shows as "Failed" on the prompt-audit
    /// page (`LLMRequestAudit.setError`). A cancelled round is not a failure.
    private func recordAuditFailure(_ error: Error, auditID: UUID) {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        owner.services.llmRequestAudit.setError(description, for: auditID)
    }

    /// Prompt audit. Capture the inputs we're
    /// about to hand the provider BEFORE the per-provider
    /// transforms (cache marker stripping, `<live_state>`
    /// splice, Anthropic block-form encoding). That gives us a
    /// provider-agnostic record of "what did we ask?" which is
    /// the question users actually have when an answer looks
    /// off ("did the AI even know I just walked 2 miles?").
    /// In-memory FIFO of 10; surfaced in Settings →
    /// Troubleshooting → AI prompt audit.
    ///
    /// The caller passes the live-state block (`renderLiveStateForCloud()`) to
    /// every provider round: today's and yesterday's recovery, HRV RMSSD and
    /// mean HR lines, plus — only while a workout is recording — the
    /// "📍 LOCATION:" line the system prompt tells the model to read. It is a
    /// few lines, not the heavy session dump, and it rides in the uncached
    /// `<live_state>` tail, keeping the Anthropic / Gemini prompt-prefix cache
    /// hot while giving the model the volatile data it's told to use.
    ///
    /// Privacy: the location line is emitted only while a workout is actively
    /// recording (LiveWorkoutBroker snapshot non-nil) — matching the
    /// ProviderConsentSheet disclosure. The recovery / HRV / HR lines go to the
    /// consented provider on every round.
    private func recordPromptAudit(
        provider: AIProvider,
        model: ModelOption,
        outbound: [ChatTurn],
        systemPrompt: String,
        tools: [ToolSpec],
        toolRounds: [[ToolExchange]]
    ) -> UUID {
        owner.services.llmRequestAudit.record(
            provider: provider.id.rawValue,
            model: model.apiID,
            systemPrompt: systemPrompt,
            messagesJSON: AssistantViewModel.auditEncodeMessages(outbound, toolRounds: toolRounds),
            toolsJSON: AssistantViewModel.auditEncodeTools(tools)
        )
    }

    /// The round's request, its body recorded on the audit entry
    /// `auditID` as it goes over the network (`ProviderRequestAudit`).
    private func sendRecordingBody(
        _ round: RoundContext, state: ToolLoopState, auditID: UUID
    ) async -> AsyncThrowingStream<AIStreamEvent, Error> {
        let liveState = await owner.contextSource.currentContext(sharing: round.sharing).renderLiveStateForCloud()
        let audit = owner.services.llmRequestAudit
        let sink: @Sendable (Data) -> Void = { body in Task { @MainActor in audit.setSentBody(body, for: auditID) } }
        return ProviderRequestAudit.$sentBodySink.withValue(sink) {
            round.provider.send(
                messages: state.outbound, model: round.model, contextRendered: liveState,
                systemPrompt: round.systemPrompt, tools: round.tools, toolRounds: state.toolRounds
            )
        }
    }

    /// One stream event: text into the buffer, tool calls into `thisRound`,
    /// usage into telemetry.
    ///
    /// after cancellation, late tool_use chunks must be dropped
    /// before they reach the resolver. Response discard is a filter, not a
    /// guarantee the bytes stop arriving — chunks can trickle in after
    /// `cancel()` returns, so we drop them here.
    private func handle(
        _ event: AIStreamEvent,
        provider: AIProvider,
        auditID: UUID,
        budgetExhausted: Bool,
        buffer: StreamTextBuffer,
        thisRound: inout [PendingToolCall]
    ) {
        switch event {
        case let .textDelta(chunk):
            buffer.append(chunk: chunk, thisRoundIsEmpty: thisRound.isEmpty)
            owner.services.llmRequestAudit.append(textDelta: chunk, to: auditID)
        case let .toolUse(id, name, inputJSON):
            guard !budgetExhausted, !Task.isCancelled else { return }
            thisRound.append(PendingToolCall(id: id, name: name, inputJSON: inputJSON))
        case let .usage(input, output, cached, cacheCreate):
            recordUsage(
                provider: provider, auditID: auditID,
                input: input, output: output, cached: cached, cacheCreate: cacheCreate
            )
        case .done:
            break
        }
    }

    /// Cache-hit telemetry: log the
    /// ratio so cache regressions are visible. >0.8 is the
    /// healthy turn-2+ target; lower means the prefix
    /// changed and every turn is paying full inference cost.
    /// Catalog-version bumps, session start, and provider-
    /// side TTL expiry are legit reasons to miss — they
    /// show as low cacheRead + high cacheCreate on
    /// Anthropic; the initial warm-up. Subsequent owner.turns
    /// should hit.
    ///
    /// Also feed `AppDependencies.current.providers.llmCacheTelemetry` so the
    /// Settings → Troubleshooting → AI cache health
    /// card has rolling counters (not just a debug
    /// log line that scrolls past).
    ///
    /// The denominator is total prompt size, not `input` alone. Provider APIs
    /// report `input_tokens` as ONLY the uncached billed portion; total
    /// processed = input + cache_read + cache_create. Dividing by `input`
    /// alone produces >100% values.
    private func recordUsage(
        provider: AIProvider,
        auditID: UUID,
        input: Int,
        output: Int,
        cached: Int,
        cacheCreate: Int
    ) {
        let totalProcessed = input + cached + cacheCreate
        let hitRatio = totalProcessed > 0 ? Double(cached) / Double(totalProcessed) : 0
        debugLog("[Assistant] usage \(provider.id.rawValue): input=\(input) output=\(output) cached=\(cached) cacheCreate=\(cacheCreate) hit_ratio=\(String(format: "%.2f", hitRatio))")
        owner.services.llmCacheTelemetry.record(
            provider: provider.id.rawValue, input: input, output: output,
            cachedRead: cached, cacheCreate: cacheCreate
        )
        owner.services.llmRequestAudit.setUsage(
            .init(
                inputTokens: input, outputTokens: output,
                cachedReadTokens: cached, cacheCreateTokens: cacheCreate
            ),
            for: auditID
        )
    }

    /// Round-end text-policy stage of
    /// `runToolUseLoop`: speakable-cursor advance (text-only rounds),
    /// pre-tool-use rewind (tool rounds), then the MetricsVerifier
    /// hallucination guard.
    ///
    /// What a round that ended text-only (no tool_use) held back from voice
    /// is released by `runOneRound` once its reply checks pass, never here.
    /// Post-budget final text is released here: the model spoke its closing
    /// line and no re-ask follows it.
    ///
    /// A round that had tool_use rewinds any pre-tool-use text the model
    /// emitted ("Based on your data…" before actually resolving the data).
    /// Chat did render it, but replacing is correct — the model itself threw
    /// it away by deciding to call a tool. Voice may already have spoken whole
    /// sentences of it (the buffer advances the cursor per sentence until the
    /// first tool_use arrives); the rewind pulls the cursor back so the next
    /// round is still spoken from its start.
    ///
    /// The numbers were checked as each sentence was published
    /// (`StreamTextBuffer`); the corrections in the text that stays are
    /// reported to the next prompt here, after the rewind.
    func applyRoundEndTextPolicy(
        thisRound: [PendingToolCall],
        budgetExhausted: Bool,
        buffer: StreamTextBuffer
    ) {
        // A text-only round's sentences are released to voice as they are
        // published, except from the first one that states a number or
        // refuses the user's data (`StreamTextBuffer.flush`): that one and
        // everything after it wait for the round's checks (`runOneRound`),
        // so a refusal the round withdraws or a number the data doesn't hold
        // is never spoken.
        if budgetExhausted {
            buffer.advanceSpeakableCursorToCurrentEnd()
        } else if !thisRound.isEmpty {
            buffer.rewindToRoundStart()
        }
        buffer.commitCorrections()
    }
}
