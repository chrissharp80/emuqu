import SwiftUI

/// Settings page where the user manages BYOK API keys for connected models.
/// Reachable from Settings → Flo.
struct AIAssistantSettingsPage: View {
    @Environment(\.dependencies) var dependencies
    var registry: ProviderRegistry { dependencies.providers.providerRegistry }
    var facts: UserFactsStore { dependencies.assistant.userFactsStore }
    var settingsManager: SettingsManager { dependencies.app.settingsManager }
    @State var refreshToken = UUID()
    @State var newFactText: String = ""
    @State var showClearFactsConfirm = false
    /// Set when Forget, or deleting a fact, could not erase what is stored.
    @State var factChangeFailed = false
    @State var tavilyKeyDraft: String = ""
    @State var tavilyKeyShown: Bool = false
    @State var tavilyKeySaveFailed = false

    var body: some View {
        settingsList
            .navigationTitle(String(localized: "Flo", bundle: LanguageManager.appBundle))
            .navigationBarTitleDisplayMode(.inline)
            .alert(String(localized: "Forget everything?", bundle: LanguageManager.appBundle), isPresented: $showClearFactsConfirm) {
                Button(String(localized: "Forget", bundle: LanguageManager.appBundle), role: .destructive) { forgetEverything() }
                Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
            } message: {
                Text(String(localized: "The AI will lose all the cross-session notes you've added. Your chat history and recovery data are not affected.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Your change couldn't be saved. Try again.", bundle: LanguageManager.appBundle), isPresented: $factChangeFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            }
    }

    /// Erases every fact and set-aside copy; says so when something is left.
    func forgetEverything() {
        factChangeFailed = !facts.clear()
    }

    // MARK: - Per-provider feature-flag toggles

    struct ProviderFlagEntry {
        let flag: FeatureFlags.Key
        let title: String
        let subtitle: String
    }

    /// Titled with `ProviderID.displayName`, the name the rest of the page
    /// (and the model picker) uses for each provider.
    var providerFlagToggles: [ProviderFlagEntry] {
        let pickerSubtitle = String(localized: "When off, it leaves the model picker and Flo never sends it anything.", bundle: LanguageManager.appBundle)
        let flags: [(FeatureFlags.Key, ProviderID)] = [
            (.providerOpenAIEnabled, .openai),
            (.providerAnthropicEnabled, .anthropic),
            (.providerGeminiEnabled, .gemini),
            (.providerGrokEnabled, .grok),
            (.providerDeepSeekEnabled, .deepseek)
        ]
        return flags.map { ProviderFlagEntry(flag: $0.0, title: $0.1.displayName, subtitle: pickerSubtitle) }
    }

    /// Two-way binding into FeatureFlags. The `_ = refreshToken` read forces a
    /// view re-eval on toggle so the row redraws with the new value (the flag
    /// store isn't an ObservableObject by design — it's read from any actor).
    func bindingFor(flag: FeatureFlags.Key) -> Binding<Bool> {
        Binding(
            get: {
                _ = refreshToken
                return dependencies.app.featureFlags.value(for: flag)
            },
            set: { newValue in
                dependencies.app.featureFlags.set(newValue, for: flag)
                // Switching off the selected provider moves the selection.
                registry.keysChanged()
                refreshToken = UUID()
            }
        )
    }

    /// Placeholder for the Tavily key field — shows the masked preview of
    /// the current key when one is saved, otherwise the format hint. Refresh
    /// is forced via `refreshToken` whenever the key is added/removed so
    /// the placeholder updates in place.
    var tavilyKeyPlaceholder: String {
        if let preview = dependencies.providers.apiKeyStore.maskedServicePreview(for: .tavilyWebSearch) {
            return preview
        }
        return "tvly-…"
    }

    var applePathStatus: String {
        let apple = registry.apple
        return apple.isAvailable ? String(localized: "Available", bundle: LanguageManager.appBundle) : String(localized: "Unavailable on this device or iOS version", bundle: LanguageManager.appBundle)
    }

    func keysChanged() {
        registry.keysChanged()
        refreshToken = UUID()
    }
}

// The page's sections, in order; each lives in a file named for its header
// (`AIAssistantSettingsPage+Routing.swift`, `+Memory`, ...).
extension AIAssistantSettingsPage {
    var settingsList: some View {
        List {
            connectedModelsSection
            onDeviceSection
            routingSection
            webSearchSection
            emailDefaultsSection
            memorySection
            languageSection
            speechRecognizerSection
            providerAvailabilitySection
            disclosureSection
        }
    }
}
