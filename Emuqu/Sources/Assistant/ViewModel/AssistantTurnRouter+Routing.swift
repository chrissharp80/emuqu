import Foundation
import os

// Provider routing and stream dispatch: choosing which model answers a turn,
// then driving the stream and its stages.

extension AssistantTurnRouter {
    // MARK: - Smart-route provider selection

    /// Adaptive-routing dispatch.
    ///
    /// A non-Apple selection, or Manual mode, always answers with the
    /// user's pick. With Apple selected, the Routing setting applies:
    ///   • **Quick** → Tier 1 (Apple Intelligence)
    ///   • **Deep** → Tier 3: a consented Grok, then DeepSeek
    ///     (`TierProviderMapper`), Apple when neither is consented
    ///   • **Auto** → session-sticky NL embedding classifier
    ///     (`SmartProviderRouter.route`); its mid and deep tiers reach the
    ///     same consented Grok or DeepSeek
    ///
    /// Tiers with no provider of their own collapse to Apple, so routing
    /// works with whatever is configured. `Mapping.collapsed` is only
    /// logged. The Tier-3 spend cap counts Deep turns that resolve to a
    /// cloud model; a Deep turn that stays on Apple costs nothing and is
    /// not counted.
    func resolveProviderForThisTurn() -> (provider: AIProvider, model: ModelOption, tier: SmartProviderRouter.Tier?) {
        // Imperative shell around the pure
        // `TurnRouter.route(inputs:)` (bottom of this file). Snapshot
        // live state → pure decision → translate back to live objects.
        // Every singleton read and side effect (classifier call,
        // session-state bumps, Tier-3 cap counter, debug logging)
        // happens here; the branch logic itself is pure and
        // parity-tested in TurnRouterTests.
        let base = makeTurnRouterInputs(tierStage: nil)
        let inputs = TurnRouter.needsTierProposal(inputs: base)
            ? base.with(tierStage: makeTierStageInputs(mode: base.routingMode))
            : base
        let decision = TurnRouter.route(inputs: inputs)
        for line in decision.logLines {
            debugLog(line)
        }
        return (liveProvider(for: decision.providerID), decision.model, decision.tier)
    }

    /// Build the pure-routing snapshot from live singletons. This is
    /// the ONLY place `resolveProviderForThisTurn`'s decision inputs
    /// are read — owner.registry, consent tracker, settings, and the voice
    /// flag are captured as values so `TurnRouter.route` stays pure.
    func makeTurnRouterInputs(tierStage: TurnRouter.TierStage?) -> TurnRouter.Inputs {
        var providerStates: [ProviderID: TurnRouter.ProviderState] = [:]
        for provider in owner.registry.allProviders {
            providerStates[provider.id] = TurnRouter.ProviderState(
                isAvailable: provider.isAvailable && owner.registry.isEnabled(provider.id),
                isConsented: !owner.services.providerConsentTracker.requiresConsent(provider.id),
                canSearchWeb: Self.providerCanSearchWeb(provider),
                defaultOrFirstModel: provider.availableModels.first(where: { $0.isDefault })
                    ?? provider.availableModels.first
            )
        }
        return TurnRouter.Inputs(
            routingMode: owner.services.settingsManager.settings.routingMode,
            selectedProviderID: owner.registry.activeProvider.id,
            selectedProviderIsAvailable: owner.registry.canSend(to: owner.registry.activeProvider),
            selectedModel: owner.registry.activeModel,
            isVoiceTurn: owner.nextSendIsVoice,
            providerOrder: owner.registry.allProviders.map(\.id),
            providers: providerStates,
            tierStage: tierStage
        )
    }

    /// Impure half of the tier stage. Runs ONLY when
    /// `TurnRouter.needsTierProposal` confirms the turn reaches tier
    /// routing (active provider is Apple, mode isn't Manual, not a
    /// voice turn) — so the side effects below fire only on turns that
    /// actually reach tier routing.
    ///
    /// Adversarial-spend cap, impure half: increment + check the
    /// daily Tier 3 counter only when this turn proposes Deep AND Deep
    /// resolves to a cloud model. A Deep turn that stays on Apple costs
    /// nothing, so it neither counts toward the cap nor gets downgraded to
    /// Auto (which could move it from the device to a cloud). The downgrade
    /// decision itself lives in `TurnRouter` (pure), keyed off this flag.
    func makeTierStageInputs(mode: RoutingMode) -> TurnRouter.TierStage? {
        guard let proposedTier = proposeTier(mode: mode) else { return nil }
        let mappings = mappingSnapshots(for: proposedTier)
        let tier3CapReached = proposedTier == .deep
            && mappings[.deep].map { $0.providerID != .apple } == true
            && !owner.services.smartProviderRouter.recordTier3UsageAndCheck()
        let latestUserMessage = owner.turns.reversed().first(where: { $0.role == .user })?.text
        return TurnRouter.TierStage(
            proposedTier: proposedTier,
            tier3CapReached: tier3CapReached,
            mappings: mappings,
            messageNeedsWebSearch: latestUserMessage.map { Self.messageNeedsWebSearch($0) } ?? false,
            webSearch: webSearchAccess()
        )
    }

    /// The tier this turn proposes, or nil for Manual mode — which is
    /// unreachable here (`needsTierProposal` is false for it): no tier stage
    /// means `TurnRouter` returns the user's pick.
    private func proposeTier(mode: RoutingMode) -> SmartProviderRouter.Tier? {
        switch mode {
        case .quick:
            return .quick
        case .deep:
            return .deep
        case .auto:
            // Find the latest user turn — that's the one we're about
            // to answer. Walk backwards in case the assistant
            // placeholder was already appended.
            guard let message = owner.turns.reversed().first(where: { $0.role == .user })?.text else {
                return owner.sessionState.currentTier
            }
            owner.sessionState.turnCount += 1
            let routed = owner.services.smartProviderRouter.route(message: message, in: owner.sessionState)
            owner.sessionState.currentTier = routed
            return routed
        case .manual:
            return nil
        }
    }

    /// Mapping snapshots for every tier this turn can resolve to:
    /// the proposal, plus `.auto` — the only downgrade target when
    /// the Tier-3 cap fires. `TierProviderMapper.mapping` is a
    /// read-only resolution, so snapshotting the extra tier has no
    /// observable effect. A mapping onto a provider switched off in Settings
    /// is replaced by Apple, so the switch stops routed traffic too.
    private func mappingSnapshots(
        for proposedTier: SmartProviderRouter.Tier
    ) -> [SmartProviderRouter.Tier: TurnRouter.MappingSnapshot] {
        var candidateTiers: [SmartProviderRouter.Tier] = [proposedTier]
        if proposedTier == .deep { candidateTiers.append(.auto) }
        var mappings: [SmartProviderRouter.Tier: TurnRouter.MappingSnapshot] = [:]
        for tier in candidateTiers {
            mappings[tier] = enabledMappingSnapshot(TierProviderMapper.mapping(for: tier, registry: owner.registry, consent: owner.services.providerConsentTracker))
        }
        return mappings
    }

    private func enabledMappingSnapshot(_ mapping: TierProviderMapper.Mapping) -> TurnRouter.MappingSnapshot {
        let apple = owner.registry.apple
        guard !owner.registry.isEnabled(mapping.provider.id), apple.isAvailable,
              let appleModel = apple.availableModels.first(where: { $0.isDefault }) ?? apple.availableModels.first
        else {
            return TurnRouter.MappingSnapshot(
                providerID: mapping.provider.id, model: mapping.model, collapsed: mapping.collapsed
            )
        }
        return TurnRouter.MappingSnapshot(providerID: .apple, model: appleModel, collapsed: true)
    }

    /// Translate a pure `TurnRouter.Decision` provider ID back to the
    /// live `AIProvider` instance. Prefers the active provider on an
    /// ID match so callers get the same instance as
    /// `owner.registry.activeProvider`; provider classes are stateless
    /// (Apple's session cache is a static), so this does not change behaviour.
    func liveProvider(for id: ProviderID) -> AIProvider {
        if owner.registry.activeProvider.id == id { return owner.registry.activeProvider }
        return owner.registry.allProviders.first(where: { $0.id == id }) ?? owner.registry.activeProvider
    }

    /// Whether a provider may run the `web_search` tool. Every cloud provider
    /// may; Apple Intelligence calls every other app tool but has this one
    /// refused (`AppleToolDispatcher.refusedTools`).
    static func providerCanSearchWeb(_ provider: AIProvider) -> Bool {
        provider.id != .apple
    }

    /// Whether the user's message asks for a web search: the one tool
    /// request Apple Intelligence can't serve (`mentionsWebSearch`).
    static func messageNeedsWebSearch(_ text: String) -> Bool {
        mentionsWebSearch(text.lowercased())
    }

    /// Broad web-search detection, for bug #10
    /// ("Web search not functioning despite being enabled with
    /// API key configured") and #18 ("Web search not available
    /// without manually switching models — unnecessary friction").
    /// Narrow patterns ("search the web", "google ") miss the
    /// common phrasing — users ask "what's the latest…" / "look
    /// up X" / "current news on Y" expecting the AI to search
    /// without saying "search the web". Apple Intelligence has
    /// no web tool; without this override the user sees Coach
    /// confidently invent answers (or hedge) for anything
    /// post-training-cutoff.
    ///
    /// "look up " counts unless it is about the user's own data ("look up my
    /// HRV"), which the app's tools answer without a web search.
    private static func mentionsWebSearch(_ t: String) -> Bool {
        if t.contains("look up "), !t.contains("look up my ") { return true }
        return [
            "search the web", "look up online", "google ", "look it up",
            "what's the latest", "whats the latest", "latest news",
            "current news", "recent news",
            "what is happening", "what's happening",
            "today's weather", "current weather", "weather forecast"
        ].contains(where: t.contains)
    }

    // MARK: - Stream dispatch

    /// Keep
    /// the reserved turn's stable id and thread THAT through the
    /// stream, resolving the live index per access. The positional
    /// index is only used as the initial hint; the id is the source
    /// of truth.
    ///
    /// Any prior in-flight stream is cancelled before the reference is
    /// replaced. Without that, rapid sends would leak background tasks that
    /// keep consuming network + tokens after their UI turn is superseded.
    ///
    /// `replyID` is the reply `regenerateLast()` replaces. It is removed only
    /// once the routed provider may take the turn, so a refused regeneration
    /// leaves the conversation as it was. A refused new message takes back
    /// the user turn `send()` appended, so the thread never ends on a
    /// question nothing will answer, and a typed one goes back to the input
    /// bar (`ComposerState.returnedDraft`).
    func dispatch(regenerating replyID: UUID? = nil) {
        let routed = routeTurnAndLogOverride()
        let (provider, voiceMode) = (routed.provider, routed.voiceMode)
        guard owner.registry.canSend(to: provider) else {
            owner.errorMessage = AssistantViewModel.unavailableMessage(for: provider.id, in: owner.registry)
            if replyID == nil, let unsent = withdrawTrailingUserTurn(), !voiceMode {
                owner.composerState.returnedDraft = unsent
            }
            return
        }
        guard consentGateAllowsDispatch(provider: provider, voiceMode: voiceMode, regenerating: replyID) else { return }
        if let replyID, let index = owner.liveTurnIndex(for: replyID) {
            owner.turns.remove(at: index)
            owner.store.save(owner.turns)
        }
        startStream(routed)
    }

    /// Reserves the reply's turn and starts the task that fills it,
    /// cancelling any stream still running.
    private func startStream(_ routed: TurnRoute) {
        let (provider, model, voiceMode) = (routed.provider, routed.model, routed.voiceMode)
        let turnID = reserveAssistantPlaceholderTurn(provider: provider, model: model, tier: routed.tier).id
        owner.isStreaming = true
        owner.errorMessage = nil
        owner.streamGeneration += 1
        let myGeneration = owner.streamGeneration
        owner.streamTask?.cancel()
        owner.streamingTurn = AssistantViewModel.StreamingTurn(turnID: turnID, provider: provider.id)
        owner.streamTask = Task { [weak owner, provider, model] in
            guard let owner else { return }
            await AssistantTurnRouter(owner: owner).runDispatchedTurn(
                provider: provider, model: model, voiceMode: voiceMode,
                turnID: turnID, generation: myGeneration
            )
        }
    }

    /// The body of the dispatch task: pre-flight metrics, context + tools
    /// assembly, system-prompt composition, the stream itself, then the
    /// post-stream effects.
    ///
    /// Post-stream effects must not
    /// run for a superseded generation. If the user tapped Stop
    /// (or a newer send started) the turn we were filling is no
    /// longer current — re-sending its content to a provider
    /// (auto-fact-extraction) after Stop, or nulling a newer
    /// turn's Apple owner.registry, are both wrong. Bail on a stale
    /// generation; `cancel()` already cleared the owner.registry and
    /// the new dispatch owns it now.
    ///
    /// Release the dispatcher's strong reference
    /// to the owner.registry once the Apple-routed turn is done. Without
    /// this, `AppDependencies.current.providers.appleToolDispatcher` retains the owner.registry
    /// across cloud-routed owner.turns and defeats `DataPurgeService`.
    ///
    /// The generation check and the post-stream effects run BEFORE
    /// `finishStream`: finishing drains a message queued during the stream,
    /// and that send's dispatch bumps the generation at once, which would make
    /// this just-completed turn look stale and skip its effects.
    private func runDispatchedTurn(
        provider: AIProvider,
        model: ModelOption,
        voiceMode: Bool,
        turnID: UUID,
        generation: Int
    ) async {
        await refreshPreFlightMetrics()
        let assembled = await assembleContextAndTools(provider: provider, model: model, turnID: turnID)
        let systemPrompt = await composeSystemPromptForTurn(
            rendered: assembled.rendered, voiceMode: voiceMode, toolMode: !assembled.tools.isEmpty
        )
        let completed = await runStreamWithErrorPolicy(StreamAttempt(
            provider: provider, model: model, outbound: assembled.outbound,
            systemPrompt: systemPrompt, tools: assembled.tools,
            factRegistry: assembled.factRegistry, turnID: turnID, voiceMode: voiceMode
        ))
        let droppedEmptyTurn = dropEmptyAssistantTurn(turnID)
        if owner.streamGeneration == generation {
            if droppedEmptyTurn { reportEmptyReply() }
            finishCurrentTurn(provider: provider, turnID: turnID, completed: completed)
        }
        await owner.tools.finishStream(generation: generation, spokenReply: voiceMode)
    }

    /// A current-generation turn that left no text. When no error explains
    /// it (a failure already set `errorMessage`) and the turn was not
    /// stopped, the reply came back empty: the banner says so, and voice
    /// mode, which speaks its recovery line only when `errorMessage` is
    /// set, tells the user instead of going silent. Grok's empty turns
    /// never get here: `GrokQuirkPolicy` gives them substitute text first.
    private func reportEmptyReply() {
        guard owner.errorMessage == nil, !Task.isCancelled else { return }
        debugLog("[Assistant] turn ended with no reply text and no error", level: .warning)
        owner.errorMessage = String(
            localized: "No answer came back from the AI. Try asking again.",
            bundle: LanguageManager.appBundle
        )
    }

    /// The end of a turn that is still the current generation: release the
    /// Apple dispatcher's registry after an Apple turn, then the post-stream
    /// effects. `completed` is whether the reply completed normally
    /// (`runStreamWithErrorPolicy`).
    private func finishCurrentTurn(provider: AIProvider, turnID: UUID, completed: Bool) {
        if provider.id == .apple { owner.services.appleToolDispatcher.setRegistry(nil) }
        applyPostStreamEffects(turnID: turnID, completed: completed)
    }

    /// Removes the reserved assistant turn when the round ended with no text
    /// (Stop before the first token, a failure before the first token, a
    /// round with neither text nor a tool call). An empty assistant message
    /// in the history is rejected by Anthropic and Gemini on the next send.
    /// Returns true when it removed the turn.
    private func dropEmptyAssistantTurn(_ turnID: UUID) -> Bool {
        guard let index = owner.liveTurnIndex(for: turnID),
              owner.turns[index].role == .assistant,
              owner.turns[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        owner.turns.remove(at: index)
        owner.store.save(owner.turns)
        return true
    }

    // MARK: - Dispatch stages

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
    /// `factRegistry` is nil only if assembly could not build one.
    struct AssembledContext {
        let rendered: String
        let outbound: [ChatTurn]
        let tools: [ToolSpec]
        let factRegistry: FactResolverRegistry?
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
    private func withdrawTrailingUserTurn() -> String? {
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
    /// `owner.factRegistryAndTools()` is synchronous — no `await` (Swift 6 warns "no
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
        let history = owner.liveTurnIndex(for: turnID).map { Array(owner.turns[..<$0]) } ?? Array(owner.turns.dropLast())
        let (outbound, dropped) = AssistantViewModel.truncateForSend(history, provider: provider.id)
        let newlyDropped = owner.unsummarizedTurns(in: dropped)
        if !newlyDropped.isEmpty {
            await owner.updateSummaryWith(
                droppedTurns: AssistantViewModel.summaryBatch(newlyDropped, provider: provider.id),
                provider: provider, model: model, contextRendered: rendered
            )
        }
        let (factRegistry, allTools) = self.owner.factRegistryAndTools()
        beginToolTurn(factRegistry)
        let tools = AssistantViewModel.trimTools(
            retrieveTools(allTools, registry: factRegistry, outbound: outbound),
            to: provider.maxToolSchemaCount
        )
        publishAppleDispatcher(provider: provider, factRegistry: factRegistry)
        await owner.checkCatalogHashStability(newHash: factRegistry.catalogHash())
        return AssembledContext(rendered: rendered, outbound: outbound, tools: tools, factRegistry: factRegistry)
    }

    /// Apple's compact render, with the ambient location it always carries
    /// on the device. The reply it produces is marked with what in it a cloud
    /// provider may not see (`AssistantContext.sensitivity`), so that reply
    /// never reaches one in later history, a summary or a memory fact.
    private func onDeviceRender(markingTurn turnID: UUID) async -> String {
        let context = await owner.contextSource.currentContext()
        owner.mark(context.sensitivity(ofRenderIncludingAmbientLocation: true), onTurn: turnID)
        owner.services.appleToolDispatcher.analysis = context
        return context.compactRender(includeAmbientLocation: true)
    }

    /// Starts the turn's per-turn tool state: the registry's rate limiter and
    /// the email bridge's ledger of drafts staged this turn. Fallbacks reuse
    /// the assembled turn, so they share both.
    private func beginToolTurn(_ factRegistry: FactResolverRegistry) {
        factRegistry.beginTurn()
        owner.services.facts.assistantEmailBridge.beginTurn()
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
    private func publishAppleDispatcher(provider: AIProvider, factRegistry: FactResolverRegistry) {
        guard provider.id == .apple else { return }
        owner.services.appleToolDispatcher.setRegistry(factRegistry)
        owner.services.appleToolDispatcher.armWebSearchEscalation(webSearchEscalationTarget(decidedProvider: provider.id) != nil)
    }

    /// The model an Apple turn moves to when Apple's model asks for
    /// `web_search`, under the routing mode, consent and web-search settings
    /// as they are now (`TurnRouter.webSearchEscalation`), for an attempt
    /// decided to `decidedProvider`; nil keeps the turn on Apple.
    func webSearchEscalationTarget(decidedProvider: ProviderID) -> (provider: AIProvider, model: ModelOption)? {
        let inputs = makeTurnRouterInputs(tierStage: nil)
        guard let target = TurnRouter.webSearchEscalation(inputs: inputs, access: webSearchAccess(), decidedProvider: decidedProvider)
        else { return nil }
        return (liveProvider(for: target.id), target.model)
    }

    /// Settings → Flo → Web search and the Tavily key, as they are now.
    private func webSearchAccess() -> TurnRouter.WebSearchAccess {
        TurnRouter.WebSearchAccess(
            isEnabled: owner.services.settingsManager.settings.enableWebSearch,
            hasTavilyKey: owner.services.apiKeyStore.hasServiceKey(for: .tavilyWebSearch)
        )
    }

    /// Prompt-composition stage of `dispatch()`, also used by every fallback
    /// (`AssistantToolRunner.fallbackSystemPrompt`).
    /// `toolMode` is true for any provider with a non-empty tool catalog,
    /// including Apple.
    ///
    /// The recent user messages are handed over so the composer's
    /// `UserCorrectionDetector` can identify correction signals (asserted
    /// values, dashboard contradictions, explicit override requests) and
    /// decide what to suppress / inject this turn. They're cleared afterwards
    /// so a subsequent unrelated send can't leak signals into a different
    /// conversation.
    func composeSystemPromptForTurn(
        rendered: String,
        voiceMode: Bool,
        toolMode: Bool
    ) async -> String {
        AssistantSystemPrompt.pendingRecentUserMessages = owner.turns.suffix(6)
            .filter { $0.role == .user && $0.maySendToEveryProvider }
            .map(\.text)
        let systemPrompt = await AssistantSystemPrompt.compose(
            services: owner.services.prompt,
            userFacts: snapshotUserFacts(),
            priorSummary: owner.priorSummary,
            contextRendered: rendered,
            compactAppReference: true,
            voiceMode: voiceMode,
            toolMode: toolMode
        )
        AssistantSystemPrompt.pendingRecentUserMessages = []
        return systemPrompt
    }

    /// Everything one provider attempt needs. Bundled because the three
    /// error-policy arms all forward the same set unchanged.
    struct StreamAttempt {
        let provider: AIProvider
        let model: ModelOption
        let outbound: [ChatTurn]
        let systemPrompt: String
        let tools: [ToolSpec]
        let factRegistry: FactResolverRegistry?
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
                factRegistry: attempt.factRegistry, turnID: attempt.turnID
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
            tools: attempt.tools, factRegistry: attempt.factRegistry,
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
            tools: attempt.tools, factRegistry: attempt.factRegistry,
            turnID: attempt.turnID, voiceMode: attempt.voiceMode
        )
        if ending == .failed { owner.tools.handleStreamFailure(error: error, turnID: attempt.turnID) }
        return ending == .answered
    }

    /// Post-stream effects stage of `dispatch()`:
    /// CoachVoiceGuard scrub + optional auto-fact extraction.
    ///
    /// Resolves the live turn position by id.
    /// Only ever invoked for the current stream generation (the caller
    /// `runDispatchedTurn` checks the generation before finishing the stream), so
    /// auto-fact-extraction never re-sends content for a cancelled /
    /// superseded turn. Extraction also needs `completed`, a reply that
    /// completed normally: a stopped, refused or failed reply is not read for
    /// facts.
    func applyPostStreamEffects(turnID: UUID, completed: Bool) {
        guard let assistantIndex = owner.liveTurnIndex(for: turnID),
              !owner.turns[assistantIndex].text.isEmpty else { return }
        scrubForCoachVoice(at: assistantIndex)
        extractFactsInBackground(from: assistantIndex, completed: completed)
    }

    /// FDA copy perimeter: scrub the assistant's accumulated reply
    /// through CoachVoiceGuard. Replaces forbidden phrases (see-a-
    /// doctor framings, danger-zone framings, speculative diagnoses)
    /// with generic deflections before the user sees the message.
    /// Streaming has already painted the raw deltas to the UI, so
    /// we overwrite the final turn text after the stream completes.
    ///
    /// Audit trail: the reason is public for telemetry; the original
    /// sentence stays private (it may carry user-specific physiological
    /// context).
    /// This is the LAST of three passes, not the
    /// only one. `StreamTextBuffer.flush` scrubs each sentence before it
    /// becomes visible and `VoiceConversationController.speak` scrubs every
    /// utterance; this whole-message pass remains for text that never went
    /// through the streaming buffer (a non-streaming provider, a canned turn,
    /// a regenerated message) and as a cheap invariant check. In the normal
    /// streaming case it finds nothing, which is the point.
    private func scrubForCoachVoice(at index: Int) {
        guard CoachVoiceGuard.containsProhibitedLanguage(owner.turns[index].text) else { return }
        let result = CoachVoiceGuard.scrub(owner.turns[index].text)
        guard result.didIntercept else { return }
        owner.turns[index].text = result.scrubbed
        owner.store.save(owner.turns)
        for trigger in result.triggers {
            Self.recordCoachVoiceInterception(reason: trigger.reason)
        }
    }

    /// Audit trail for a perimeter interception.
    ///
    /// The reason is `%{public}` because it names a rule, never user text; the
    /// matched sentence stays out of the log entirely because it carries the
    /// user's physiological context.
    static func recordCoachVoiceInterception(reason: String) {
        os_log(
            "CoachVoiceGuard intercepted: %{public}@",
            log: OSLog(subsystem: "com.flow.recovery", category: "assistant"),
            type: .info,
            reason
        )
    }

    /// Optional: run cross-session memory extraction in the background
    /// after the visible response completes.
    private func extractFactsInBackground(from assistantIndex: Int, completed: Bool) {
        guard owner.factsStore.autoExtractEnabled,
              let exchange = Self.factExtractionExchange(in: owner.turns, at: assistantIndex, completed: completed)
        else { return }
        Task.detached(priority: .background) {
            await self.owner.runAutoFactExtraction(userText: exchange.userText, assistantText: exchange.assistantText)
        }
    }

    /// The exchange fact extraction reads: the user message and the reply at
    /// `assistantIndex`. Nil unless the reply completed normally and is not
    /// marked incomplete, and the turn before it is the user's message, so a
    /// failed or partial reply is never mined for facts. Nil too when either
    /// turn is one not every provider may see (`ChatTurn.maySendToEveryProvider`):
    /// a fact taken from it rides in every later system prompt, to whichever
    /// provider answers.
    static func factExtractionExchange(
        in turns: [ChatTurn],
        at assistantIndex: Int,
        completed: Bool
    ) -> (userText: String, assistantText: String)? {
        guard completed, assistantIndex >= 1, assistantIndex < turns.count,
              !turns[assistantIndex].incomplete else { return nil }
        let userTurn = turns[assistantIndex - 1]
        guard userTurn.role == .user, userTurn.maySendToEveryProvider, turns[assistantIndex].maySendToEveryProvider else { return nil }
        return (userTurn.text, turns[assistantIndex].text)
    }

    func snapshotUserFacts() async -> String {
        owner.factsStore.systemPromptBlock()
    }
}
