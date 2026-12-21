// The stages `dispatch()` runs before the stream: routing, the consent gate,
// the reply placeholder, pre-flight metrics, context and tools, and the system prompt.

import Foundation
import os

extension AssistantTurnRouter {
    /// Where one turn was routed. `tier` is nil when smart routing didn't
    /// classify the turn (the user's saved provider was used as-is).
    struct TurnRoute {
        let provider: AIProvider
        let model: ModelOption
        let tier: SmartProviderRouter.Tier?
        let voiceMode: Bool
    }

    /// Everything the dispatch loop needs to make one provider call.
    /// `rendered` is empty for tool-use providers (they pull facts on demand);
    /// `factRegistries` hands each round the registry for its own provider.
    struct AssembledContext {
        let rendered: String
        let outbound: [ChatTurn]
        let tools: [ToolSpec]
        let factRegistries: TurnFactRegistries
    }

    /// Routing stage of `dispatch()`: resolve the
    /// provider/model/tier for this turn, consume the one-shot voice
    /// flag, and log smart-routing overrides.
    ///
    /// Smart per-turn routing: when the user has
    /// turned on Settings → Flo → Smart routing AND has both Apple
    /// Intelligence available AND a paid cloud provider configured,
    /// route lookup / email / summarize tasks to Apple (free,
    /// on-device) and reasoning tasks to the user's selected cloud
    /// provider. The user's saved active provider is the
    /// SOURCE OF TRUTH for which cloud model to use; we never
    /// promote a provider they didn't configure.
    ///
    /// Surface routing overrides: if smart-routing
    /// sent the turn to a provider that isn't the user's saved
    /// active selection, log it visibly so the user (and the
    /// Troubleshooting export) can see the swap rather than
    /// silently hearing "Sonnet here" when they picked Grok.
    func routeTurnAndLogOverride() -> TurnRoute {
        let routed = resolveProviderForThisTurn()
        let voiceMode = owner.nextSendIsVoice
        owner.nextSendIsVoice = false
        let saved = owner.services.providerRegistry.activeProvider
        if routed.provider.id != saved.id {
            let tierLabel = routed.tier.map { String($0.rawValue) } ?? "n/a"
            debugLog(
                "[Assistant] smart-routing override: user selected \(saved.id.rawValue), this turn routed to \(routed.provider.id.rawValue) (tier=\(tierLabel))",
                level: .warning
            )
        }
        return TurnRoute(provider: routed.provider, model: routed.model, tier: routed.tier, voiceMode: voiceMode)
    }

    /// Consent last-gate stage of `dispatch()`.
    /// Returns false (and surfaces the consent sheet) when the routed
    /// provider lacks data-sharing consent.
    /// Consent must gate the provider the turn is
    /// ACTUALLY routed to, not just the saved active provider that
    /// send() checked. Voice-mode bypass and tier routing can
    /// resolve to a DIFFERENT cloud vendor (classic hole: active =
    /// Apple, which is consent-exempt, + a cloud key on file → the
    /// early check passed and the bypass shipped HRV/sleep/location
    /// context to a never-consented provider). PrivacyInfo.xcprivacy
    /// declares chat content leaves the device only after
    /// per-provider consent via ProviderConsentSheet — enforce that
    /// here, the last gate before the network. The resolution layer
    /// now prefers consented providers, so this should rarely fire;
    /// it is the hard guarantee.
    ///
    /// Pops the user turn `send()` appended so the post-consent re-send
    /// (acknowledgeConsentAndContinue → send) doesn't duplicate it, and saves
    /// the history so a relaunch before the next save doesn't bring the unsent
    /// message back. `send()` and `regenerateLast()` check the active
    /// provider's consent before they reach here, and routing only moves a
    /// turn to a consented provider, so in practice this never fires.
    ///
    /// A held regeneration (`replyID` set) removes nothing: the reply it
    /// would replace is still in place, and the request is held as a
    /// regeneration of the question before it.
    func consentGateAllowsDispatch(provider: AIProvider, voiceMode: Bool, regenerating replyID: UUID? = nil) -> Bool {
        guard owner.services.providerConsentTracker.requiresConsent(provider.id) else { return true }
        if replyID != nil, let question = owner.turns.last(where: { $0.role == .user }) {
            owner.pendingConsentRequest = AssistantViewModel.PendingConsentRequest(
                provider: provider.id, text: question.text, fromVoice: false, regenerate: true
            )
        } else if replyID == nil, let unsent = withdrawTrailingUserTurn() {
            owner.pendingConsentRequest = AssistantViewModel.PendingConsentRequest(
                provider: provider.id, text: unsent, fromVoice: voiceMode, regenerate: false
            )
        }
        debugLog("[Assistant] dispatch blocked — routed provider \(provider.id.rawValue) has no data-sharing consent; surfacing consent sheet", level: .warning)
        return false
    }

    /// Takes back the user turn a refused send appended, saving the history
    /// so a relaunch does not bring it back. Returns its text, or nil when
    /// the thread does not end on a user turn.
    func withdrawTrailingUserTurn() -> String? {
        guard let last = owner.turns.last, last.role == .user else { return nil }
        owner.turns.removeLast()
        owner.store.save(owner.turns)
        return last.text
    }

    /// Placeholder-reservation stage of
    /// `dispatch()`. Returns the reserved turn's index AND stable id.
    ///
    /// The reserved turn's `UUID` is exposed too. The positional `Int` is only
    /// valid at the instant of reservation — any array mutation
    /// (clearConversation `owner.turns = []`, regenerateLast `remove(at:)`,
    /// the consent-gate `removeLast()`, owner.tools.handleStreamFailure removal)
    /// shifts every later index, so a lingering stream Task would write
    /// tokens into the WRONG turn. Callers thread the id and re-resolve
    /// the live index per access via `AssistantTranscript.liveTurnIndex(for:)`.
    func reserveAssistantPlaceholderTurn(
        provider: AIProvider,
        model: ModelOption,
        tier: SmartProviderRouter.Tier?
    ) -> (index: Int, id: UUID) {
        // Reserve an empty assistant turn the stream fills in.
        // Tag with `.coach` so the chat
        // bubble can render the subsystem identification chip.
        // Also stamp the routed tier so the bubble can
        // render the tier indicator (• green / • blue / • purple).
        let assistantTurn = ChatTurn(
            role: .assistant,
            text: "",
            providerID: provider.id,
            modelID: model.apiID,
            subsystem: .coach,
            routedTierRaw: tier?.rawValue
        )
        owner.turns.append(assistantTurn)
        return (owner.turns.count - 1, assistantTurn.id)
    }

    /// Pre-flight metrics stage of `dispatch()`.
    ///
    /// Make sure training metrics are fresh BEFORE
    /// the model gets a turn. Without this the AI reads whatever
    /// was cached on the last dashboard open and can quote different
    /// CTL/ATL than the dashboard, because
    /// the cache sync-snapshot returns stale data and only
    /// schedules a refresh for *next* time. Awaiting a refresh
    /// here costs at most one HealthKit fetch (~100–500 ms on a
    /// warm cache, no-op when already fresh) but guarantees the
    /// tools the LLM is about to call return the same numbers
    /// the user sees on the Load page.
    ///
    /// This deliberately does NOT block on the 400-day historical series
    /// (`awaitHistoricalSeries()`). That series is built in a fire-and-forget
    /// Task detached from `refresh()` (see TrainingMetricsCache) and feeds only
    /// `training.load.by_date(…)`, a single tool that returns `notRecorded`
    /// when the series isn't ready — the model can ask again or accept the
    /// answer. Waiting for the Banister replay (1–4 s on cold launch) would
    /// hold the first network call for that one tool; the detached build
    /// continues in the background and the next send hits warm cache.
    func refreshPreFlightMetrics() async {
        await owner.services.trainingMetricsCache.refresh()
    }

    /// Context + tools assembly stage of
    /// `dispatch()`: compact-render gating, token-aware truncation
    /// (+ dropped-turn summarization), cached fact owner.registry, BM25 tool
    /// retrieval, provider tool cap, Apple dispatcher publication, and
    /// the catalog-hash stability check.
    ///
    /// The compact-render dump is gated to Apple only. Sending the
    /// ~2 K-token dump to every cloud provider on every send would:
    ///   • double the input-token tax per send (~500 ms–2 s
    ///     longer time-to-first-token)
    ///   • break Anthropic's prompt cache, since the dump contains
    ///     per-second timestamps (`snapshot_age_sec`, `Generated:`
    ///     line, live HR, etc.) that change every turn — every send
    ///     would rebuild the cache prefix
    /// Cloud providers have full tool catalog access; if they need the
    /// headline numbers they call `dashboard.summary` or equivalent. One extra
    /// tool round trip (~1 s) for the queries that need it beats paying the
    /// dump cost on every single turn.
    ///
    /// Tool-use path: Apple on-device uses the rendered-context flow;
    /// every other provider builds a Fact Catalog tool schema and the dispatch
    /// loop resolves tools locally.
    ///
    /// Perf: owner.registry + tool schema are cached on the view-model —
    /// building both on every send (25 namespace resolvers + a full tree walk
    /// for the schema) is a real hit.
    ///
    /// Apple gets the tool catalog too. The `AppleFoundationToolAdapter` +
    /// `AppleToolDispatcher` pair makes the same `[ToolSpec]` reachable from
    /// inside an iOS-26 `LanguageModelSession(tools:)`, so Apple is not forced
    /// into `supportsToolUse = false`.
    ///
    /// The closing `owner.checkCatalogHashStability` is the byte-identity debug
    /// check: hash the serialised schema per-send
    /// and warn if it drifts for reasons other than availability boundary
    /// crossings. Log-only — it doesn't fail the send — because
    /// availability-driven changes (a new month, a first workout recorded) ARE
    /// expected. A cache-miss pattern correlated with a changed hash is the
    /// diagnostic signal.
    ///
    /// Token-aware truncation: producers expect alternating user/assistant
    /// ending with user, so the history is cut just before the assistant
    /// placeholder `turnID` reserved, then the oldest owner.turns drop until
    /// we're under the per-provider token budget. Cut at the placeholder, not
    /// at the last turn: a question the medical guard answered on the device
    /// while this turn waited (`send` appends that pair after the
    /// placeholder) is not part of this turn's history. Dropped owner.turns
    /// get summarized so context isn't lost — one extra short call on the
    /// provider this turn was routed to, only when turns not yet in the
    /// summary have fallen out of the window, one budget-sized batch per send
    /// (`AssistantViewModel.summaryBatch`).
    ///
    /// `owner.factTools()` is synchronous — no `await` (Swift 6 warns "no
    /// async operations occur within 'await'"). It is MainActor-isolated, but
    /// we're already inside a Task started from this @MainActor view-model, so
    /// isolation is satisfied without the keyword.
    func assembleContextAndTools(
        provider: AIProvider,
        model: ModelOption,
        turnID: UUID
    ) async -> AssembledContext {
        let supportsToolUse = provider.id != .apple
        let rendered = supportsToolUse ? "" : await onDeviceRender(markingTurn: turnID)
        let factRegistries = startToolTurn()
        let history = owner.liveTurnIndex(for: turnID).map { Array(owner.turns[..<$0]) } ?? Array(owner.turns.dropLast())
        let (outbound, dropped) = AssistantViewModel.truncateForSend(history, provider: provider.id)
        let newlyDropped = owner.unsummarizedTurns(in: dropped, for: provider.id)
        if !newlyDropped.isEmpty {
            await owner.updateSummaryWith(
                droppedTurns: AssistantViewModel.summaryBatch(newlyDropped, provider: provider.id),
                provider: provider, model: model, contextRendered: rendered
            )
        }
        let wholeData = factRegistries.wholeDataRegistry
        let tools = AssistantViewModel.trimTools(
            retrieveTools(owner.factTools(), registry: wholeData, outbound: outbound),
            to: provider.maxToolSchemaCount
        )
        publishAppleDispatcher(provider: provider, factRegistries: factRegistries)
        await owner.checkCatalogHashStability(newHash: wholeData.catalogHash())
        return AssembledContext(rendered: rendered, outbound: outbound, tools: tools, factRegistries: factRegistries)
    }

    /// Apple's compact render, with the ambient location and the Apple
    /// Health data it always carries on the device. The reply it produces is
    /// marked with what in it a cloud provider may not see
    /// (`AssistantContext.sensitivity`, `HealthDataSharing.replyMark`), so
    /// that reply never reaches one in later history, a summary or a memory
    /// fact.
    private func onDeviceRender(markingTurn turnID: UUID) async -> String {
        let context = await owner.contextSource.currentContext(sharing: .allData)
        let location = context.sensitivity(ofRenderIncludingAmbientLocation: true)
        owner.mark(TurnSensitivity.strictest(location, HealthDataSharing.allData.replyMark), onTurn: turnID)
        owner.services.appleToolDispatcher.analysis = context
        return context.compactRender(includeAmbientLocation: true)
    }

    /// Starts the turn's per-turn tool state: the registries, each of whose
    /// rate limiter starts when a round first asks for it
    /// (`TurnFactRegistries`), and the email bridge's ledger of drafts staged
    /// this turn. Fallbacks reuse the assembled turn, so they share both.
    private func startToolTurn() -> TurnFactRegistries {
        owner.services.onDeviceFacts.assistantEmailBridge.beginTurn()
        let owner = owner
        return TurnFactRegistries { sharing in owner.factRegistry(for: sharing) }
    }

    /// Per-request BM25 tool retrieval (`ToolRetriever`). The tools passed
    /// in are the compact schema (`CompactToolRouter.schema`: 24 read
    /// tools plus up to 23 action tools), which is under `targetK` of 48,
    /// so the retriever returns them unchanged; it filters only if that
    /// schema grows past `targetK`. Apple Intelligence, whose window holds
    /// only a few tools, ranks this list by relevance itself before it
    /// trims it (`AppleFoundationProvider.fittingTools`).
    ///
    /// The query is the last user message plus the previous user turn, so
    /// multi-turn references ("what about the day before") match.
    ///
    /// The caller applies the provider cap after this (`trimTools`, which
    /// keeps the first entries). No provider's cap is below the compact
    /// schema's size today, so the cap changes nothing; one that were would
    /// cut the schema in its own order, since a list under `targetK` is not
    /// ranked.
    private func retrieveTools(
        _ tools: [ToolSpec],
        registry: FactResolverRegistry,
        outbound: [ChatTurn]
    ) -> [ToolSpec] {
        let lastUserText = outbound.last(where: { $0.role == .user })?.text ?? ""
        let priorUserText = outbound.dropLast().last(where: { $0.role == .user })?.text ?? ""
        let query = priorUserText.isEmpty ? lastUserText : lastUserText + " " + priorUserText
        return ToolRetriever.retrieve(
            query: query, tools: tools, targetK: 48, catalogHash: registry.catalogHash()
        )
    }

    /// When Apple is the active provider, publish the owner.registry to
    /// `AppDependencies.current.providers.appleToolDispatcher` so the `Tool` adapter handlers can resolve
    /// calls. Cleared after the stream completes (via the `defer`-equivalent
    /// at the end of the dispatch task). Cloud providers don't need this —
    /// they emit `toolUse` stream events that flow through
    /// `CompactToolRouter` at the AssistantViewModel layer.
    ///
    /// The dispatcher is also told whether a `web_search` call may move the
    /// turn to a cloud model that can search (`webSearchEscalationTarget`).
    private func publishAppleDispatcher(provider: AIProvider, factRegistries: TurnFactRegistries) {
        guard provider.id == .apple else { return }
        owner.services.appleToolDispatcher.setRegistry(factRegistries.registry(for: .apple))
        owner.services.appleToolDispatcher.armWebSearchEscalation(webSearchEscalationTarget(decidedProvider: provider.id) != nil)
    }

    /// Prompt-composition stage of `dispatch()`, also used by every fallback
    /// (`AssistantToolRunner.fallbackSystemPrompt`).
    /// `toolMode` is true for any provider with a non-empty tool catalog,
    /// including Apple.
    ///
    /// The recent user messages are handed to the composer so its
    /// `UserCorrectionDetector` can identify correction signals (asserted
    /// values, dashboard contradictions, explicit override requests) and
    /// decide what to suppress / inject this turn.
    ///
    /// The prompt is for `provider`: the memory facts, the summary and the
    /// correction reminder leave out what it may not be given
    /// (`UserFactsStore.systemPromptBlock(for:)`,
    /// `AssistantViewModel.summaryText(for:)`,
    /// `MetricsVerifier.pendingCorrectionsBlock(for:)`).
    func composeSystemPromptForTurn(
        for provider: ProviderID,
        rendered: String,
        voiceMode: Bool,
        toolMode: Bool
    ) async -> String {
        await AssistantSystemPrompt.compose(
            for: provider,
            services: owner.services.prompt,
            userFacts: snapshotUserFacts(for: provider),
            priorSummary: owner.summaryText(for: provider),
            contextRendered: rendered,
            compactAppReference: true,
            voiceMode: voiceMode,
            toolMode: toolMode,
            recentUserMessages: owner.turns.suffix(Self.recentUserMessageWindow)
                .filter { $0.role == .user && $0.maySendToEveryProvider }
                .map(\.text)
        )
    }

    /// How many of the latest turns are read for the user's corrections.
    private static let recentUserMessageWindow = 6
}
