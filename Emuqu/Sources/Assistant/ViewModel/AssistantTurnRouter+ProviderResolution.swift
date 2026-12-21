// Which provider and model answer a turn: the smart-route inputs, the tier
// proposal, and where an Apple turn goes when it needs web search.

import Foundation
import os

extension AssistantTurnRouter {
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

    /// Whether the user's message asks for something only a web search
    /// answers, in English and the languages the app ships: the one tool
    /// request Apple Intelligence can't serve. Read by the same phrase
    /// patterns the router's classifier reads (`CapabilityMarkers`). A
    /// request for one of the app's own actions (email, contacts,
    /// directions, routes, notes) stays with Apple, which carries it out
    /// itself, even when a word in it reads as the web ("save this route as
    /// Sunset Loop"); a lookup in the user's own data ("look up my HRV") is
    /// not a web request either. A turn Apple's model then answers with
    /// `web_search` moves at run time (`TurnRouter.webSearchEscalation`).
    static func messageNeedsWebSearch(_ text: String) -> Bool {
        let needs = CapabilityMarkers.requirement(of: text)
        return needs.needsWeb && !needs.needsTools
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

    /// Settings → Flo → Web search and whether a search can be sent, as
    /// they are now.
    private func webSearchAccess() -> TurnRouter.WebSearchAccess {
        TurnRouter.WebSearchAccess(
            isEnabled: owner.services.settingsManager.settings.enableWebSearch,
            hasSearchRoute: owner.services.webSearchService.hasRoute
        )
    }
}
