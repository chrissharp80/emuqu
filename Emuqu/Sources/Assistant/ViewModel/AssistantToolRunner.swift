import Combine
import Foundation
import os.log
import SwiftUI

/// The tool-use dispatch loop: sending a turn to a provider, running whatever
/// tools it asks for, feeding the results back, and deciding what to do when a
/// provider fails or refuses.
///
/// It holds the view model only as `ToolRunnerHost`, the turn state,
/// services and registry the loop uses (`AssistantTurnHosts.swift`).
/// A plain strong reference: the view model builds a runner on demand
/// (`AssistantViewModel.tools`) and never stores it, so no cycle forms.
@MainActor
struct AssistantToolRunner {
    let owner: any ToolRunnerHost
}

extension AssistantToolRunner {
    /// Hard cap on tool calls per user turn. Stops runaway loops (a
    /// misbehaving model that keeps retrying a failing resolver) and keeps
    /// worst-case round-trip latency bounded.
    ///
    /// Coaching-context queries commonly need: workout.live.snapshot +
    /// historical_baseline + today_readiness + race_predictions + per-route
    /// history + recent splits + sport baseline + a comparison call. A cap of
    /// four forces the model to either bundle weakly via composites or skip
    /// data it should have fetched.
    ///
    /// Each round = one full HTTP round trip to the provider (~800–2000 ms).
    /// Real coaching turns rarely use more than 4–6 tools; a higher
    /// ceiling just gives misbehaving models room to
    /// wander. Eight covers every real coaching path from the list above and
    /// keeps pathological turns bounded at 8 × ~1 s.
    static let maxToolCallsPerTurn = 8

    /// Whether `error` is the user's Stop: `CancellationError`, or
    /// `AIProviderError.cancelled` while the task is cancelled, which is how
    /// a provider stream reports the same Stop (`ProviderStream.failure`).
    static func isStop(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        guard case AIProviderError.cancelled? = error as? AIProviderError else { return false }
        return Task.isCancelled
    }

    /// Whether any resolved tool call so far changed something the user
    /// keeps or the app's state, by the write its action declares for the
    /// arguments the call ran with (`CompactToolRouter.declaredWrite`). A turn
    /// that made such a call is never started over on another model, which
    /// would make it again. A turn with no registry ran no tool.
    static func ranMutatingTool(_ toolRounds: [[ToolExchange]], registry: FactResolverRegistry?) -> Bool {
        guard let registry else { return false }
        return toolRounds.joined().contains { call in
            CompactToolRouter.declaredWrite(toolName: call.toolName, rawArgs: call.inputJSON, in: registry)?.changesSomething ?? false
        }
    }

    /// Accumulator for a single tool_use seen during one streaming round.
    struct PendingToolCall {
        let id: String
        let name: String
        let inputJSON: String
    }

    /// Run the provider.send / resolve-tools / provider.send … loop until
    /// the model stops asking for tools or we hit the budget. Text deltas
    /// from every round accumulate into the same assistant turn so the user
    /// sees one continuous answer regardless of how many internal tool hops
    /// happened.
    ///
    /// Grok-only quirk handling (the announce-but-don't-call retry counter and
    /// the end-of-turn fallback substitution) lives in `GrokQuirkPolicy`
    /// (`GrokQuirkPolicy.swift`). The substitution runs only on a normal
    /// finish: a thrown failure leaves the turn to the fallback chain or the
    /// error banner.
    ///
    /// The policy receives the stable turn id (not a positional index) so it
    /// resolves the live turn at flush time.
    ///
    /// A failure that another model could answer, after this turn already ran
    /// a tool that changes something (its declared write policy,
    /// `CompactToolRouter.declaredWrite`), is not handed on:
    /// it is rethrown as `PickedModelFailure`, which no fallback catches. A
    /// fallback starts the turn over from the user's message and would run
    /// that tool again (a second contact, a second staged email, the route
    /// re-engaged).
    ///
    /// Returns whether this provider ran a mutating tool during the turn,
    /// so a caller can tell an empty reply that changed something from one
    /// that did nothing. It also records the provider as the one streaming
    /// the turn (`AssistantViewModel.streamingTurn`), which a withdrawal of
    /// its consent stops, and marks the reply with the data it is written
    /// with (`startStreaming`).
    @discardableResult
    func runToolUseLoop(
        provider: AIProvider,
        model: ModelOption,
        outbound: [ChatTurn],
        systemPrompt: String,
        tools: [ToolSpec],
        factRegistries: TurnFactRegistries?,
        turnID: UUID
    ) async throws -> Bool {
        startStreaming(turnID, on: provider)
        var state = ToolLoopState(outbound: outbound)
        var grokQuirks = GrokQuirkPolicy(owner: owner, provider: provider, turnID: turnID)
        while true {
            // Honor Stop between rounds — without this, hitting Stop between
            // a tool_result and the next send() still proceeds to the next
            // round because async for-in loops don't auto-throw on cancel.
            try Task.checkCancellation()
            let round = RoundContext(
                provider: provider, model: model, systemPrompt: systemPrompt,
                tools: tools, factRegistries: factRegistries, turnID: turnID
            )
            let done = try await runRoundKeepingActionsOnThisModel(round, state: &state, grokQuirks: &grokQuirks)
            if done {
                grokQuirks.substituteFallbackIfTurnEndedBlankOrAnnounced()
                return ranMutatingTool(round, state.toolRounds)
            }
        }
    }

    /// Records `provider` as the one streaming `turnID`, and marks the reply
    /// with what it is written with (`HealthDataSharing.replyMark`): a reply
    /// written with Apple Health data never reaches a provider not given it.
    private func startStreaming(_ turnID: UUID, on provider: AIProvider) {
        owner.streamingTurn = AssistantViewModel.StreamingTurn(turnID: turnID, provider: provider.id)
        owner.mark(HealthDataSharing.forProvider(provider.id).replyMark, onTurn: turnID)
    }

    /// `runOneRound`, with a failure another model could answer turned into
    /// `PickedModelFailure` once the turn has run a mutating tool (see
    /// `runToolUseLoop`).
    private func runRoundKeepingActionsOnThisModel(
        _ round: RoundContext,
        state: inout ToolLoopState,
        grokQuirks: inout GrokQuirkPolicy
    ) async throws -> Bool {
        do {
            return try await runOneRound(round, state: &state, grokQuirks: &grokQuirks)
        } catch let error as AIProviderError where error.isFallbackable && ranMutatingTool(round, state.toolRounds) {
            throw PickedModelFailure(providerID: round.provider.id, underlying: error)
        }
    }

    /// Whether this round's provider has run a mutating tool this turn: in
    /// the tool loop's rounds, read against the registry it called, or, on
    /// Apple, which runs its tools inside the session, through
    /// `AppleToolDispatcher`.
    private func ranMutatingTool(_ round: RoundContext, _ toolRounds: [[ToolExchange]]) -> Bool {
        if Self.ranMutatingTool(toolRounds, registry: round.factRegistries?.registry(for: round.provider.id)) { return true }
        return round.provider.id == .apple && owner.services.appleToolDispatcher.ranMutatingTool
    }

    /// Everything the tool loop carries between rounds.
    ///
    /// `budgetExhausted`: after we feed back a budget-exceeded result, the
    /// next `send()` is ALLOWED one more pass for the model to compose a final
    /// text answer — but we drop any further tool_use blocks on the floor and
    /// force-exit so a misbehaving model can't loop us to death.
    struct ToolLoopState {
        var outbound: [ChatTurn]
        /// How many of `outbound` are the conversation itself; the turns the
        /// loop appends after them are its own re-asks, not the user's words.
        private(set) var conversationTurnCount: Int
        var conversation: ArraySlice<ChatTurn> { outbound.prefix(conversationTurnCount) }
        var toolRounds: [[ToolExchange]] = []
        var totalToolCalls = 0
        var budgetExhausted = false
        /// Set once the turn has been re-asked after a refusal made without a lookup.
        var reaskedBlindRefusal = false
        /// Set once the turn has been re-asked after claiming a change no tool made.
        var reaskedUnmadeChange = false
        /// Set once the turn has been re-asked for numbers its data doesn't hold.
        var reaskedUngrounded = false

        init(outbound: [ChatTurn]) {
            self.outbound = outbound
            conversationTurnCount = outbound.count
        }
    }

    /// The parts of a tool-loop round that don't change between rounds.
    struct RoundContext {
        let provider: AIProvider
        let model: ModelOption
        let systemPrompt: String
        let tools: [ToolSpec]
        let factRegistries: TurnFactRegistries?
        let turnID: UUID

        /// What this round's provider may be given.
        var sharing: HealthDataSharing { .forProvider(provider.id) }
    }

    /// One round of the loop. Returns true when the loop should stop.
    ///
    /// The round-local text buffer snapshots the round-start text length (for
    /// the pre-tool-use rewind) and owns the 33 ms publish throttle and the
    /// speakable-cursor advance. See `StreamTextBuffer`.
    /// The buffer resolves the live turn by id, not by position.
    ///
    /// The post-budget pass is a one-shot: the model spoke its closing text,
    /// so we exit regardless of whether it tried more tools.
    ///
    /// An empty round normally means the model is done — but we guard against
    /// the announce-but-don't-do pattern before exiting, see `GrokQuirkPolicy`
    /// (`GrokQuirkPolicy.swift`).
    private func runOneRound(
        _ round: RoundContext,
        state: inout ToolLoopState,
        grokQuirks: inout GrokQuirkPolicy
    ) async throws -> Bool {
        let services = owner.services
        let sharing = round.sharing
        let buffer = StreamTextBuffer(owner: owner, turnID: round.turnID) { services.verifiedAppState(sharing: sharing) }
        let thisRound = try await consumeStreamRound(round, state: state, buffer: buffer)
        applyRoundEndTextPolicy(
            thisRound: thisRound, budgetExhausted: state.budgetExhausted,
            buffer: buffer
        )
        if state.budgetExhausted { return await closeBudgetPass(round, state: &state, buffer: buffer) }
        if thisRound.isEmpty {
            guard let nudge = await textOnlyRoundNudge(round, state: &state, buffer: buffer, grokQuirks: &grokQuirks) else {
                buffer.advanceSpeakableCursorToCurrentEnd()
                return true
            }
            state.outbound.append(nudge)
            return false
        }
        try requireConsentForTools(of: round.provider)
        return try await recordResolutions(thisRound, round: round, state: &state)
    }

    /// The closing pass after the tool budget: its numbers are checked as a
    /// text-only round's are, cutting rather than re-asking, before its held
    /// text is shown and voice may speak it. Ends the loop.
    private func closeBudgetPass(_ round: RoundContext, state: inout ToolLoopState, buffer: StreamTextBuffer) async -> Bool {
        _ = unmadeChangeNudge(round, state: &state, buffer: buffer, mayReask: false)
        _ = await ungroundedNumbersNudge(round, state: &state, buffer: buffer, mayReask: false)
        buffer.advanceSpeakableCursorToCurrentEnd()
        return true
    }

    /// Tool calls run only while the AI Assistant is on and the provider that
    /// asked for them still has data-sharing consent and is switched on. Web search, weather and
    /// route lookups send the model's arguments to outside services, so a
    /// withdrawal during the turn stops them as well as the next request.
    /// Checked before each batch and again after it; within the batch each
    /// call checks for itself (`toolRefusal`).
    private func requireConsentForTools(of provider: AIProvider) throws {
        try Self.requireConsentForTools(of: provider.id, consent: owner.services.providerConsentTracker)
        guard owner.services.settingsManager.settings.enableAIAssistant, owner.registry.isEnabled(provider.id) else {
            debugLog("[Assistant] tool calls not run — \(provider.id.rawValue) was switched off", level: .warning)
            throw AIProviderError.consentWithdrawn(provider.id)
        }
    }

    /// Why one tool call from `provider` may not run now, as the result the
    /// call gets in place of running: its consent was withdrawn or it was
    /// switched off since the batch began, so nothing goes to an outside
    /// service. Nil when it may run.
    private func toolRefusal(for provider: AIProvider) -> FactValue? {
        do {
            try requireConsentForTools(of: provider)
            return nil
        } catch {
            return .missing(
                reason: .invalidParameter,
                detail: "sharing with \(provider.id.displayName) was switched off during this turn, so this tool did not run"
            )
        }
    }

    static func requireConsentForTools(of provider: ProviderID, consent: ProviderConsentTracker) throws {
        guard consent.requiresConsent(provider) else { return }
        debugLog("[Assistant] tool calls not run — \(provider.rawValue) has no data-sharing consent", level: .warning)
        throw AIProviderError.consentWithdrawn(provider)
    }

    /// Resolve this round's tool calls into `state` and report whether the
    /// loop should stop (it never should here — resolution always feeds
    /// another round).
    ///
    /// Consent withdrawn while the batch ran ends the loop here, before the
    /// results would go back to the model.
    private func recordResolutions(
        _ thisRound: [PendingToolCall],
        round: RoundContext,
        state: inout ToolLoopState
    ) async throws -> Bool {
        let resolution = try await resolveToolCalls(
            thisRound: thisRound, totalToolCalls: state.totalToolCalls, round: round
        )
        state.toolRounds.append(resolution.exchanges)
        state.totalToolCalls += thisRound.count
        if resolution.overBudget { state.budgetExhausted = true }
        try requireConsentForTools(of: round.provider)
        return false
    }

    /// Tool-resolution + budget stage of
    /// `runToolUseLoop`. Resolves each pending call through
    /// `CompactToolRouter` (or emits the budget / no-owner.registry missing
    /// envelope) and reports whether this round crossed the per-turn
    /// budget. The budget is per call: the calls that still fit under
    /// `maxToolCallsPerTurn` resolve, and only the ones past it (the 9th
    /// onward) get the budget-exceeded envelope.
    ///
    /// Resolver cancellation rule: check `Task.isCancelled`
    /// before dispatching resolver work and between each resolve so a
    /// batch of parallel tool calls doesn't keep running after the
    /// user has moved on. Resolvers are cheap closures (microseconds)
    /// but the check keeps the contract honest for future heavier
    /// implementations that might hit the archive or network.
    ///
    /// Consent is checked the same way: a call awaits the outside world
    /// (web search, geocoding), the user can withdraw consent meanwhile, and
    /// every later call in the batch is then refused (`toolRefusal`).
    private func resolveToolCalls(
        thisRound: [PendingToolCall],
        totalToolCalls: Int,
        round: RoundContext
    ) async throws -> (exchanges: [ToolExchange], overBudget: Bool) {
        try Task.checkCancellation()
        let budgetLeft = max(0, Self.maxToolCallsPerTurn - totalToolCalls)
        var exchanges: [ToolExchange] = []
        exchanges.reserveCapacity(thisRound.count)
        for (offset, pending) in thisRound.enumerated() {
            try Task.checkCancellation()
            exchanges.append(ToolExchange(
                toolUseID: pending.id,
                toolName: pending.name,
                inputJSON: pending.inputJSON,
                resultJSON: await resultJSON(for: pending, overBudget: offset >= budgetLeft, round: round)
            ))
        }
        return (exchanges, thisRound.count > budgetLeft)
    }

    /// One tool call's result envelope.
    ///
    /// Over budget and no-owner.registry both emit the same envelope shape the
    /// owner.registry uses, so the model sees one consistent absence format
    /// end-to-end.
    ///
    /// Otherwise the call routes through `CompactToolRouter` so the
    /// polymorphic tool names (`get_session`, `get_today`, etc.) the model
    /// sees in the schema can be translated back to the underlying
    /// fact-catalog keys. Action tools and `lookup_fact` flow through to the
    /// owner.registry.
    ///
    /// resolveTool is async. Sync facts still
    /// resolve inline (microseconds); the `.awaitable` ones (web search,
    /// HealthKit, geo) suspend this loop instead of parking the main thread
    /// behind a semaphore bridge.
    private func resultJSON(
        for pending: PendingToolCall,
        overBudget: Bool,
        round: RoundContext
    ) async -> String {
        let asOf = owner.services.now
        if overBudget {
            return FactValue.missing(
                reason: .rateLimited, detail: "tool budget exceeded for this turn"
            ).toolResultJSON(asOf: asOf)
        }
        if let refusal = toolRefusal(for: round.provider) { return refusal.toolResultJSON(asOf: asOf) }
        guard let registry = round.factRegistries?.registry(for: round.provider.id) else {
            return FactValue.missing(reason: .internalError, detail: "no resolver registered").toolResultJSON(asOf: asOf)
        }
        let router = CompactToolRouter(registry: registry)
        return await router.resolveTool(name: pending.name, argsJSON: pending.inputJSON).toolResultJSON(asOf: registry.now())
    }
}
