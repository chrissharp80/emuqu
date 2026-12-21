import Foundation

/// Holds the six AI provider implementations and tracks which one + which
/// model is currently selected for the chat tab.
///
/// The selection is persisted in UserDefaults — keys never go through here;
/// they live in `APIKeyStore`.
@Observable
@MainActor
final class ProviderRegistry {
    // MARK: - Singleton

    // MARK: - Providers

    // One instance each, shared by `allProviders` and `activeProvider`, so
    // the active provider is the same object as `apple`, `anthropic`, ….
    let apple: AppleFoundationProvider
    let anthropic: AnthropicProvider
    let openai: OpenAIProvider
    let gemini: GeminiProvider
    let grok: GrokProvider
    let deepseek: DeepSeekProvider

    /// The order every provider list follows: Apple first, then the cloud
    /// providers. Fallback and routing pick the first match in it, so the
    /// order is behaviour.
    static let providerOrder: [ProviderID] = [.apple, .anthropic, .openai, .gemini, .grok, .deepseek]

    var allProviders: [AIProvider] {
        Self.providerOrder.map { registeredProvider($0) }
    }

    /// The registry's one instance of the provider with `id`.
    func registeredProvider(_ id: ProviderID) -> AIProvider {
        switch id {
        case .apple: return apple
        case .anthropic: return anthropic
        case .openai: return openai
        case .gemini: return gemini
        case .grok: return grok
        case .deepseek: return deepseek
        }
    }

    /// Friendly display name for a model identified by its (provider, apiID)
    /// pair. Used by chat bubbles to render "Sonnet 4.6" instead of the raw
    /// "claude-sonnet-4-6" API string. A stored chat from a model that has
    /// left the catalog keeps the name it was shown under; an ID in neither
    /// list shows as the apiID itself.
    func displayName(forApiID apiID: String, providerID: ProviderID) -> String {
        if let provider = allProviders.first(where: { $0.id == providerID }),
           let model = provider.availableModels.first(where: { $0.apiID == apiID }) {
            return model.displayName
        }
        return Self.retiredDisplayNames[apiID] ?? apiID
    }

    /// Names of models the catalog used to list, for chats saved while
    /// they were selectable.
    static let retiredDisplayNames: [String: String] = [
        "gpt-5.4-nano": "GPT-5.4 nano",
        "gemini-3.1-flash-lite": "3.1 Flash-Lite",
        "gemini-3-flash": "3 Flash",
        "gemini-3.1-pro": "3.1 Pro",
        "grok-4-1-fast-non-reasoning": "Grok 4.1 Fast (instant)",
        "grok-4-1-fast-reasoning": "Grok 4.1 Fast (reasoning)",
        "grok-4": "Grok 4",
        "deepseek-chat": "DeepSeek Chat (V3.2)",
        "deepseek-reasoner": "DeepSeek Reasoner (V3.2)"
    ]

    // MARK: - Selection (persisted)

    private static let providerKey = "assistant.activeProvider"
    private static let modelKey = "assistant.activeModelID"

    private(set) var activeProvider: AIProvider
    private(set) var activeModel: ModelOption
    /// Cached availability for the active provider.
    /// Each `AIProvider.isAvailable` call hits the Keychain via
    /// `APIKeyStore.hasKey(for:)` → `SecItemCopyMatching`,
    /// which is synchronous and ~1-3 ms. Hot paths (chat input bar's
    /// `canSend`, send button's color, prefab chip's enabled state)
    /// would call this 3-4 times per render, a noticeable main-thread
    /// block per keystroke. So the result is cached here as an
    /// observable property, refresh only when keys change or active
    /// provider changes. View renders read the cached bool — zero
    /// Keychain access per keystroke.
    private(set) var activeProviderAvailable: Bool = false

    /// `refreshAvailabilityCache()` must run on EVERY branch, not
    /// only the third (nothing-available), so it is a single end-of-init
    /// call. A branch that returned early would leave the availability
    /// cache at its default `false`, so a user with saved keys would get
    /// `composerState.canSend = false` and a send button disabled until
    /// they changed providers or updated a key.
    /// The key store, the provider switches and the perf signposts, resolved on use.
    private let services: ProviderRegistryServices

    init(services: ProviderRegistryServices) {
        self.services = services
        let providerServices = services.providers
        let apple = AppleFoundationProvider(services: providerServices)
        let anthropic = AnthropicProvider(services: providerServices)
        let openai = OpenAIProvider(services: providerServices)
        let gemini = GeminiProvider(services: providerServices)
        let grok = GrokProvider(services: providerServices)
        let deepseek = DeepSeekProvider(services: providerServices)
        self.apple = apple
        self.anthropic = anthropic
        self.openai = openai
        self.gemini = gemini
        self.grok = grok
        self.deepseek = deepseek
        let restored = Self.restoreSelection(
            from: [apple, anthropic, openai, gemini, grok, deepseek], fallback: apple, flags: services.featureFlags
        )
        activeProvider = restored.provider
        activeModel = restored.model
        refreshAvailabilityCache()
    }

    /// Restore last selection if it's still available, else fall back.
    private static func restoreSelection(
        from all: [AIProvider], fallback: AIProvider, flags: FeatureFlags
    ) -> (provider: AIProvider, model: ModelOption) {
        if let saved = savedSelection(from: all, flags: flags) { return saved }
        // Otherwise: prefer Apple (free) if available, then any enabled
        // provider with a key
        if let firstAvailable = all.first(where: { $0.isAvailable && isEnabled($0.id, flags: flags) }),
           let model = defaultModel(of: firstAvailable) {
            return (firstAvailable, model)
        }
        // Nothing available — show Apple by default; UI will gate sending.
        return (fallback, AppleFoundationProvider.model)
    }

    /// The provider the user picked last, if it is still available and
    /// switched on. A saved model ID that is no longer in the catalog
    /// (renamed in an update) keeps the provider and takes its default model.
    private static func savedSelection(
        from all: [AIProvider], flags: FeatureFlags
    ) -> (provider: AIProvider, model: ModelOption)? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: providerKey),
              let providerID = ProviderID(rawValue: raw),
              let provider = all.first(where: { $0.id == providerID }),
              provider.isAvailable, isEnabled(provider.id, flags: flags)
        else { return nil }
        let savedModelID = defaults.string(forKey: modelKey)
        guard let model = provider.availableModels.first(where: { $0.apiID == savedModelID })
            ?? defaultModel(of: provider) else { return nil }
        return (provider, model)
    }

    /// A provider's default model, or its first if none is flagged default.
    private static func defaultModel(of provider: AIProvider) -> ModelOption? {
        provider.availableModels.first(where: { $0.isDefault }) ?? provider.availableModels.first
    }

    /// Recompute the cached availability bool. Call:
    ///   - After a key is set/removed (via `keysChanged()`)
    ///   - After `setActive(...)` swaps the active provider
    ///   - At app launch via deferred init
    ///
    /// A provider switched off in Settings counts as unavailable here, so
    /// the composer cannot send to it.
    func refreshAvailabilityCache() {
        services.keyboardPerfSignpost.event("ProviderRegistry.refreshAvailabilityCache")
        let active = canSend(to: activeProvider)
        if activeProviderAvailable != active { activeProviderAvailable = active }
    }

    // MARK: - Selection API

    /// Providers that have a chance of working right now.
    /// (Apple always shows; paid providers only show when their key is set
    /// AND the corresponding `FeatureFlags` kill switch is on.
    /// Toggling a switch off in Settings → Flo
    /// removes the provider from the picker without requiring key removal.)
    var visibleProviders: [AIProvider] {
        allProviders.filter { provider in
            guard provider.id == .apple || services.apiKeyStore.hasKey(for: provider.id) else { return false }
            return isEnabled(provider.id)
        }
    }

    /// Whether the provider's Settings switch is on. Map ProviderID →
    /// FeatureFlags.Key. Apple is always allowed (no kill switch — it runs
    /// on-device, no rate-limit / TOS concerns). Every path that can send a
    /// turn to a provider without the picker (restore, fallback chain,
    /// routing) checks this too, so switching a provider off stops all
    /// traffic to it, not only its picker row.
    func isEnabled(_ id: ProviderID) -> Bool {
        Self.isEnabled(id, flags: services.featureFlags)
    }

    private static func isEnabled(_ id: ProviderID, flags: FeatureFlags) -> Bool {
        switch id {
        case .apple: return true
        case .anthropic: return flags.value(for: .providerAnthropicEnabled)
        case .openai: return flags.value(for: .providerOpenAIEnabled)
        case .gemini: return flags.value(for: .providerGeminiEnabled)
        case .grok: return flags.value(for: .providerGrokEnabled)
        case .deepseek: return flags.value(for: .providerDeepSeekEnabled)
        }
    }

    /// Whether a turn may go to `provider`: it has what it needs to answer
    /// (`isAvailable`: a key, or Apple Intelligence on this device) and its
    /// Settings switch is on.
    func canSend(to provider: AIProvider) -> Bool {
        provider.isAvailable && isEnabled(provider.id)
    }

    func setActive(provider: AIProvider, model: ModelOption? = nil) {
        let chosen: ModelOption = if let model, provider.availableModels.contains(model) {
            model
        } else {
            provider.availableModels.first(where: { $0.isDefault })
                ?? provider.availableModels[0]
        }
        activeProvider = provider
        activeModel = chosen
        persist()
        refreshAvailabilityCache()
    }

    func setActive(model: ModelOption) {
        guard let provider = allProviders.first(where: { $0.id == model.providerID }) else { return }
        activeProvider = provider
        activeModel = model
        persist()
        refreshAvailabilityCache()
    }

    /// Call after a key is added/removed or a provider switch changes, so the
    /// registry can re-evaluate the active provider.
    ///
    /// A provider switched off never stays selected: with no working provider
    /// to move to, the selection falls back to Apple Intelligence as it does
    /// at launch (`restoreSelection`), and the composer is gated on Apple's
    /// availability. One that only lost its key stays selected, so the user
    /// is told which key is missing.
    func keysChanged() {
        // If the active provider just lost its key or was switched off, fall
        // back to any working one.
        if !canSend(to: activeProvider) {
            if let fallback = visibleProviders.first(where: { $0.isAvailable }) {
                setActive(provider: fallback)
            } else if !isEnabled(activeProvider.id) {
                setActive(provider: apple)
            }
        }
        refreshAvailabilityCache()
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(activeProvider.id.rawValue, forKey: Self.providerKey)
        defaults.set(activeModel.apiID, forKey: Self.modelKey)
    }
}

/// The services the provider registry reads, and nothing else. Each accessor
/// resolves on use, as the container's do.
struct ProviderRegistryServices: Sendable {
    private let container: AppDependencies

    init(_ container: AppDependencies) { self.container = container }

    var apiKeyStore: APIKeyStore { container.providers.apiKeyStore }
    var featureFlags: FeatureFlags { container.app.featureFlags }
    var keyboardPerfSignpost: KeyboardPerfSignpost { container.app.keyboardPerfSignpost }
    /// What the registry builds each provider with.
    var providers: AIProviderServices { AIProviderServices(container) }
}

/// The services an AI provider reads, and nothing else. The registry builds
/// every provider with one; each accessor resolves on use, as the
/// container's do.
struct AIProviderServices: Sendable {
    private let container: AppDependencies

    init(_ container: AppDependencies) { self.container = container }

    var apiKeyStore: APIKeyStore { container.providers.apiKeyStore }
    var appleIntelligenceStatus: AppleIntelligenceStatus { container.providers.appleIntelligenceStatus }
    @MainActor
    var appleToolDispatcher: AppleToolDispatcher { container.providers.appleToolDispatcher }
    var keyboardPerfSignpost: KeyboardPerfSignpost { container.app.keyboardPerfSignpost }
    var liveWorkoutBroker: LiveWorkoutBroker { container.assistant.liveWorkoutBroker }
    var settingsManager: SettingsManager { container.app.settingsManager }
    @MainActor
    var providerConsentTracker: ProviderConsentTracker { container.providers.providerConsentTracker }
    @MainActor
    var providerRegistry: ProviderRegistry { container.providers.providerRegistry }

    /// Whether `provider` may receive a request now: the AI Assistant is on,
    /// and the provider has data-sharing consent and is not switched off in
    /// Settings → Flo.
    @MainActor
    func maySend(to provider: ProviderID) -> Bool {
        settingsManager.settings.enableAIAssistant
            && !providerConsentTracker.requiresConsent(provider) && providerRegistry.isEnabled(provider)
    }
}
