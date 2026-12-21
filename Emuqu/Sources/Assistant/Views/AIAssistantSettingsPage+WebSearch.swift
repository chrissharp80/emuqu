// The web search section: the toggle and the Tavily key row, its field and
// its save and remove actions. A user with Claude set up can search without
// a Tavily key, through their Claude key (`WebSearchService.Route`).

import SwiftUI

extension AIAssistantSettingsPage {
    /// Web Search
    ///
    /// Off by default. The user must opt in AND have a route to search
    /// through: a Tavily key, or Claude set up with its notice accepted.
    /// We surface the toggle and the Tavily key together so the dependency
    /// is visible (you can't just flip the toggle and have it work) and the
    /// "Get a Tavily API key" link is one tap away from where the key
    /// gets pasted.
    var webSearchSection: some View {
        Section {
            webSearchFields
        } header: {
            Text(String(localized: "Web Search", bundle: LanguageManager.appBundle))
        } footer: {
            webSearchFooter
        }
    }

    @ViewBuilder
    var webSearchFields: some View {
        webSearchToggle
        tavilyKeyRow
        tavilyKeyActions
        tavilyKeyLink
    }

    /// Shows whether Flo can search now: on only while the user has turned
    /// it on and a search route exists (`WebSearchService.hasRoute`): a
    /// Tavily key, or Claude set up with its notice accepted. Without one it
    /// is off, can't be turned on, and says what is needed; a setting left on
    /// without one is turned off when the section appears
    /// (`settleWebSearchSetting`), so adding a key later does not start
    /// searches the user did not turn on with it.
    var webSearchToggle: some View {
        let canSearch = canSearchWeb
        return Toggle(isOn: Binding(
            get: { webSearchIsOn },
            set: { settingsManager.settings.enableWebSearch = $0 }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Allow web search", bundle: LanguageManager.appBundle))
                    .font(.body)
                webSearchToggleCaption(canSearch: canSearch)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!canSearch)
        .onAppear(perform: settleWebSearchSetting)
    }

    private func webSearchToggleCaption(canSearch: Bool) -> Text {
        canSearch
            ? Text(String(localized: "The AI can look up authoritative sources (research papers, manufacturer docs) for questions Emuqu's own data can't answer.", bundle: LanguageManager.appBundle))
            : Text(String(localized: "Needs your Tavily API key, or Claude set up with your Claude key. Save a Tavily key below, or set up Claude above, to turn this on.", bundle: LanguageManager.appBundle))
    }

    var canSearchWeb: Bool {
        dependencies.providers.webSearchService.hasRoute
    }

    /// The switch as it shows: the setting, and a route to search through.
    var webSearchIsOn: Bool {
        WebSearchService.isOn(setting: settingsManager.settings.enableWebSearch, hasSearchRoute: canSearchWeb)
    }

    /// Turns the stored setting off when no search route exists, so the
    /// stored setting says what the switch shows.
    func settleWebSearchSetting() {
        if settingsManager.settings.enableWebSearch != webSearchIsOn {
            settingsManager.settings.enableWebSearch = webSearchIsOn
        }
    }

    var tavilyKeyRow: some View {
        HStack {
            tavilyKeyField
            tavilyKeyVisibilityButton
        }
    }

    @ViewBuilder
    private var tavilyKeyField: some View {
        if tavilyKeyShown {
            TextField("tvly-…", text: $tavilyKeyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
        } else {
            SecureField(tavilyKeyPlaceholder, text: $tavilyKeyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
        }
    }

    private var tavilyKeyVisibilityButton: some View {
        Button {
            tavilyKeyShown.toggle()
        } label: {
            Image(systemName: tavilyKeyShown ? "eye.slash" : "eye")
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tavilyKeyShown
            ? String(localized: "Hide key", bundle: LanguageManager.appBundle)
            : String(localized: "Show key", bundle: LanguageManager.appBundle))
    }

    var tavilyKeyActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                saveTavilyKeyButton
                Spacer()
                removeTavilyKeyButton
            }
            if tavilyKeySaveFailed {
                Text(String(localized: "The key couldn't be saved to the keychain. Try again.", bundle: LanguageManager.appBundle))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Keeps the typed key in the field when the Keychain write fails, so
    /// the user can retry without pasting it again.
    var saveTavilyKeyButton: some View {
        Button {
            let stored = dependencies.providers.apiKeyStore.setServiceKey(tavilyKeyDraft, for: .tavilyWebSearch)
            tavilyKeySaveFailed = !stored
            if stored { tavilyKeyDraft = "" }
            refreshToken = UUID()
        } label: {
            Label(String(localized: "Save key", bundle: LanguageManager.appBundle), systemImage: "key.fill")
        }
        .disabled(tavilyKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    @ViewBuilder
    var removeTavilyKeyButton: some View {
        if dependencies.providers.apiKeyStore.hasServiceKey(for: .tavilyWebSearch) {
            Button(role: .destructive, action: removeTavilyKey) {
                Label(String(localized: "Remove key", bundle: LanguageManager.appBundle), systemImage: "trash")
            }
        }
    }

    /// A failed Keychain delete is logged; the key stays saved and the page
    /// keeps showing it (masked placeholder, Remove button), so the user
    /// sees it is still there.
    func removeTavilyKey() {
        if !dependencies.providers.apiKeyStore.removeServiceKey(for: .tavilyWebSearch) {
            debugLog("[Settings] Tavily key removal failed — the key is still in the keychain", level: .warning)
        }
        settleWebSearchSetting()
        refreshToken = UUID()
    }

    @ViewBuilder
    var tavilyKeyLink: some View {
        if let tavilyURL = URL(string: "https://app.tavily.com/sign-in") {
            Link(destination: tavilyURL) {
                Label(String(localized: "Get a Tavily API key", bundle: LanguageManager.appBundle), systemImage: "link")
                    .font(.callout)
            }
        }
    }

    @ViewBuilder
    var webSearchFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: """
                When enabled, the AI may search the web for questions your on-device data can't answer — research, hardware specs, \
                firmware updates. With a Tavily key saved, every AI provider searches through Tavily. Without one, if you've set \
                up Claude, searches use your Claude key: the search query alone goes to Anthropic, which runs the search, \
                whichever AI provider you're using. Searches for research and hardware questions are limited to authority \
                sources (PubMed, manufacturer docs, established training-science blogs), known content-farm sites are blocked, \
                and a query is refused if it carries a number in digits, or a number, an age or a sex in words in English or \
                another language Emuqu is translated into.
                """, bundle: LanguageManager.appBundle))
            Text(String(localized: "Web results are reference material, not medical advice. The AI is rule-bound to cite source URLs and never synthesize new training/diet protocols from search content.", bundle: LanguageManager.appBundle))
                .foregroundStyle(.secondary)
            Text(String(localized: "Your Tavily key is stored in the iOS Keychain on this device, never synced to iCloud. Search queries are sent to Tavily, or to Anthropic when no Tavily key is saved — see their privacy policies.", bundle: LanguageManager.appBundle))
                .foregroundStyle(.secondary)
            Text(String(localized: "Searches through your Claude key are billed to your Anthropic account, like your other Claude requests.", bundle: LanguageManager.appBundle))
                .foregroundStyle(.secondary)
        }
        .font(.footnote)
    }
}
