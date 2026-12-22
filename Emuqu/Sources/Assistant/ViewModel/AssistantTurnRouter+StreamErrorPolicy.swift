// Running a turn's stream under the error policy: stop, safety refusal,
// web-search escalation and the fallback chain for a provider failure.

import Foundation
import os

extension AssistantTurnRouter {
    /// Everything one provider attempt needs. Bundled because the three
    /// error-policy arms all forward the same set unchanged.
    struct StreamAttempt {
        let provider: AIProvider
        let model: ModelOption
        let outbound: [ChatTurn]
        let systemPrompt: String
        let tools: [ToolSpec]
        let factRegistries: TurnFactRegistries?
        let turnID: UUID
        let voiceMode: Bool
    }

    /// Stream-execution stage of `dispatch()`:
    /// runs the tool-use loop under the error policy
    /// (cancellation / safety refusal / fallbackable provider failure).
    ///
    /// A safety refusal (`AIProviderError.isAppleGuardrail`) is shown as the
    /// answer and never re-sent to another provider: the Foundation Models
    /// acceptable-use terms forbid circumventing the framework's guardrails.
    /// A cloud vendor's safety stop (`.blockedReply`) is treated the same
    /// way: it reaches `handleStreamFailure`, which keeps any text already
    /// shown and puts the refusal in the banner.
    /// Only failures that say nothing about the content (context overflow,
    /// model unavailable, network, auth, no credit) may move on to another
    /// provider, through `handleFallbackableFailure`, as far as the routing
    /// mode allows; `AIProviderError.isFallbackable` is false for a refusal,
    /// so it cannot take that path either. A failure after the turn ran a
    /// mutating tool arrives as `PickedModelFailure` and is shown, not handed
    /// on (`AssistantToolRunner.runToolUseLoop`).
    ///
    /// The user's Stop arrives as `CancellationError` or, from a provider
    /// stream, as `AIProviderError.cancelled` while the task is cancelled;
    /// both end the turn quietly. Shown as a failure, the second put
    /// "Request cancelled." on whatever turn the user had started since.
    ///
    /// Returns true when the reply completed normally: the tool loop
    /// finished, or a fallback answered in its place. A stopped, refused or
    /// failed turn returns false, and so does one that ran a mutating tool
    /// and wrote no reply, which gets a note instead
    /// (`AssistantToolRunner.noteActionWithoutReply`).
    func runStreamWithErrorPolicy(_ attempt: StreamAttempt) async -> Bool {
        do {
            let ranAction = try await owner.tools.runToolUseLoop(
                provider: attempt.provider, model: attempt.model, outbound: attempt.outbound,
                systemPrompt: attempt.systemPrompt, tools: attempt.tools,
                factRegistries: attempt.factRegistries, turnID: attempt.turnID
            )
            return !(ranAction && owner.tools.noteActionWithoutReply(turnID: attempt.turnID))
        } catch let error where AssistantToolRunner.isStop(error) {
            // swallow-ok: cancellation is the expected outcome of the user tapping
            // stop; the partial response is kept and the streaming flag is dropped
            // by the caller.
            return false
        } catch AIProviderError.needsWebSearch {
            return await escalateForWebSearch(attempt)
        } catch let error as AIProviderError where error.isFallbackable {
            return await handleFallbackableFailure(error, attempt: attempt)
        } catch {
            owner.tools.handleStreamFailure(error: error, turnID: attempt.turnID)
            return false
        }
    }

    /// Apple's model asked for `web_search` before any of its reply was
    /// shown and before a tool changed the user's data, and the dispatcher
    /// ended the attempt (`AIProviderError.needsWebSearch`). The turn runs on
    /// the cloud model that can search (`webSearchEscalationTarget`, read
    /// again in case consent or settings changed meanwhile), through the
    /// fallback path, which re-stamps the bubble to that model. When that
    /// model fails, or none is left, Apple answers once more with web search
    /// refused: `runFallbackLoop` hands the dispatcher a fresh turn, which
    /// does not escalate. A refusal by Apple's guardrail never reaches here.
    ///
    /// Returns true when one of them answered.
    private func escalateForWebSearch(_ attempt: StreamAttempt) async -> Bool {
        await runWebSearchEscalation(attempt, target: webSearchEscalationTarget(decidedProvider: attempt.provider.id))
    }

    /// `escalateForWebSearch` with its target resolved: `target`, then Apple
    /// (`attempt.provider`) with web search refused.
    func runWebSearchEscalation(_ attempt: StreamAttempt, target: (provider: AIProvider, model: ModelOption)?) async -> Bool {
        let label = target.map { "\($0.provider.id.rawValue):\($0.model.apiID)" } ?? "none"
        debugLog("[Assistant] web search escalation: Apple asked for web_search; running the turn on \(label)")
        var chain: [(AIProvider, ModelOption)] = []
        if let target { chain.append((target.provider, target.model)) }
        chain.append((attempt.provider, attempt.model))
        let ending = await owner.tools.tryFallbacks(
            chain, outbound: attempt.outbound,
            tools: attempt.tools, factRegistries: attempt.factRegistries,
            turnID: attempt.turnID, voiceMode: attempt.voiceMode
        )
        if ending == .failed {
            owner.tools.handleStreamFailure(error: AIProviderError.needsWebSearch, turnID: attempt.turnID)
        }
        return ending == .answered
    }

    /// Generic provider-failure fallback: a missing API key or credit
    /// moves the turn to the next provider. Auth failures,
    /// rate limits, network errors, and "model unavailable"
    /// all qualify. Walk the configured providers in
    /// preference order (user's chosen first — already
    /// tried — then other clouds, Apple last) and try each
    /// until one succeeds. If they all fail, surface the
    /// ORIGINAL error so the user sees their chosen
    /// provider's actual problem rather than e.g. "Gemini
    /// also rejected this."
    ///
    /// Log the primary failure reason BEFORE
    /// entering the fallback chain. Without this, the
    /// debug log only shows `fallback → openai:...` and
    /// the underlying cause (Anthropic 429? auth? stream
    /// format?) is invisible. The fallback message itself
    /// logs the destination, not the source.
    ///
    /// `TurnRouter.failureFallback` decides which models may step in: none
    /// with a cloud model selected or in Manual (every turn goes to the
    /// pick, and the error says so), Apple only in Quick, any accepted
    /// model in Auto and Deep.
    ///
    /// Returns true only when a fallback answered the turn.
    private func handleFallbackableFailure(_ error: AIProviderError, attempt: StreamAttempt) async -> Bool {
        let chain = TurnRouter.allowedFallbacks(
            owner.tools.orderedFallbackProviders(after: attempt.provider),
            under: TurnRouter.failureFallback(
                mode: owner.services.settingsManager.settings.routingMode,
                selectedProviderID: owner.registry.activeProvider.id
            )
        )
        debugLog("[Assistant] primary \(attempt.provider.id.rawValue):\(attempt.model.apiID) failed (\(error.localizedDescription)) — \(chain.count) fallback(s) allowed", level: .warning)
        guard !chain.isEmpty else {
            let failure = PickedModelFailure(providerID: attempt.provider.id, underlying: error)
            owner.tools.handleStreamFailure(error: failure, turnID: attempt.turnID)
            return false
        }
        let ending = await owner.tools.tryFallbacks(
            chain, outbound: attempt.outbound,
            tools: attempt.tools, factRegistries: attempt.factRegistries,
            turnID: attempt.turnID, voiceMode: attempt.voiceMode
        )
        if ending == .failed { owner.tools.handleStreamFailure(error: error, turnID: attempt.turnID) }
        return ending == .answered
    }
}
