// The per-provider key editor: the key field, its save and remove actions, and
// the provider's data-sharing consent.

import SwiftUI

struct APIKeyEditorView: View {
    @Environment(\.dependencies) var dependencies
    let provider: AIProvider
    let onChange: () -> Void

    @State var keyText: String = ""
    @State var hasExistingKey: Bool = false
    @State var saveStatus: SaveStatus = .idle
    @State private var showWithdrawConfirm = false
    @State private var showConsentSheet = false
    /// Observed rather than read through `.shared` at each call site: the row
    /// has to redraw the instant consent changes, and `acknowledgedProviders`
    /// already publishes exactly that.
    private var consent: ProviderConsentTracker { dependencies.providers.providerConsentTracker }
    /// Bound once rather than located at each call site below, so the
    /// dependency is visible in one place.
    var keys: APIKeyStore { dependencies.providers.apiKeyStore }
    enum SaveStatus { case idle, saved, removed, failed }

    @ViewBuilder
    var body: some View {
        Form {
            apiKeySection
            dataSharingSection
            keyUsageSection
        }
        .navigationTitle(provider.id.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hasExistingKey = keys.hasKey(for: provider.id)
        }
        .alert(String(localized: "Stop sharing with this provider?", bundle: LanguageManager.appBundle), isPresented: $showWithdrawConfirm) {
            Button(String(localized: "Withdraw", bundle: LanguageManager.appBundle), role: .destructive) { withdrawConsent() }
            Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {}
        } message: {
            Text(String(localized: "Emuqu will stop sending your data to this provider. You'll be asked to agree again before it resumes. Data the provider already received is governed by their policy, not by this setting.", bundle: LanguageManager.appBundle))
        }
    }

    // MARK: - Data sharing

    /// Consent status and the withdrawal control.
    ///
    /// `ProviderConsentTracker.revoke(_:)` needs a control the user can reach:
    /// Apple requires consent to be withdrawable, and without one a user who
    /// agreed to hosted processing could take it back only by deleting the app.
    @ViewBuilder
    private var dataSharingSection: some View {
        if ProviderConsentTracker.providersRequiringConsent.contains(provider.id) {
            Section {
                consentStatusRow
                withdrawConsentButton
            } header: {
                Text(String(localized: "Data Sharing", bundle: LanguageManager.appBundle))
            } footer: {
                Text(String(localized: "Emuqu asks once per provider before sending anything. Withdrawing takes effect immediately — the next request asks again.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// Tappable while not agreed: it opens the same disclosure the first send
    /// shows, so the user can agree here instead of only by sending a message.
    @ViewBuilder
    private var consentStatusRow: some View {
        if consent.requiresConsent(provider.id) {
            Button { showConsentSheet = true } label: { consentStatusLabel }
                .foregroundStyle(.primary)
                .sheet(isPresented: $showConsentSheet) { settingsConsentSheet }
        } else {
            consentStatusLabel
        }
    }

    private var settingsConsentSheet: some View {
        ProviderConsentSheet(
            provider: provider.id,
            onAccept: { consent.acknowledge(provider.id); onChange() },
            onDecline: {},
            fromSettings: true
        )
    }

    private var consentStatusLabel: some View {
        LabeledContent {
            Text(consentStatusText).foregroundStyle(.secondary)
        } label: {
            Text(String(localized: "Sharing consent", bundle: LanguageManager.appBundle))
        }
    }

    /// "Agreed 25 Aug 2026" or "Not agreed" — the date comes from the consent
    /// record so the user can see which disclosure they actually accepted.
    private var consentStatusText: String {
        guard !consent.requiresConsent(provider.id) else {
            return String(localized: "Not agreed", bundle: LanguageManager.appBundle)
        }
        guard let granted = consent.consentGrantedAt(provider.id) else {
            return String(localized: "Agreed", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Agreed \(granted.formatted(date: .abbreviated, time: .omitted))", bundle: LanguageManager.appBundle)
    }

    @ViewBuilder
    private var withdrawConsentButton: some View {
        if !consent.requiresConsent(provider.id) {
            Button(role: .destructive) { showWithdrawConfirm = true } label: {
                Text(String(localized: "Withdraw consent", bundle: LanguageManager.appBundle))
            }
        }
    }

    private func withdrawConsent() {
        consent.revoke(provider.id)
        onChange()
    }

    private var apiKeySection: some View {
        Section {
            apiKeyField
            saveKeyButton
            removeKeyButton
        } header: {
            Text(String(localized: "API Key", bundle: LanguageManager.appBundle))
        } footer: {
            apiKeyStatusText
        }
    }

    /// Each vendor's key prefix, as a format hint in the empty field.
    private static func keyPlaceholder(for id: ProviderID) -> String {
        switch id {
        case .anthropic: "sk-ant-..."
        case .openai, .deepseek: "sk-..."
        case .gemini: "AIza..."
        case .grok: "xai-..."
        case .apple: ""
        }
    }

    private var apiKeyField: some View {
        SecureField(Self.keyPlaceholder(for: provider.id), text: $keyText)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    private var saveKeyButton: some View {
        Button {
            let stored = keys.setKey(keyText, for: provider.id)
            if stored { keyText = "" }
            hasExistingKey = keys.hasKey(for: provider.id)
            saveStatus = stored ? .saved : .failed
            onChange()
        } label: {
            Text(hasExistingKey ? String(localized: "Replace key", bundle: LanguageManager.appBundle) : String(localized: "Save key", bundle: LanguageManager.appBundle))
        }
        .disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    @ViewBuilder
    private var removeKeyButton: some View {
        if hasExistingKey {
            Button(role: .destructive) {
                removeKeyAndConsent()
            } label: {
                Text(String(localized: "Remove key", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// Removing the key also withdraws consent.
    ///
    /// If these were separate, a user who removed a key
    /// to stop hosted processing would keep a live acknowledgement on file, and
    /// re-adding the key months later would resume sending with no second
    /// prompt — the user's clearest possible "stop" gesture leaving the door
    /// open. Revoking is the
    /// safer default: the cost of being wrong is one extra tap.
    ///
    /// Consent is withdrawn even when the Keychain delete fails, so nothing
    /// more is sent. The page then reports what is true: the key is still
    /// saved (its masked preview and Remove button stay), not "Key removed".
    private func removeKeyAndConsent() {
        let removed = keys.removeKey(for: provider.id)
        consent.revoke(provider.id)
        if !removed {
            debugLog("[Settings] \(provider.id.rawValue) key removal failed — the key is still in the keychain", level: .warning)
        }
        hasExistingKey = keys.hasKey(for: provider.id)
        saveStatus = removed ? .removed : .idle
        onChange()
    }

    @ViewBuilder
    private var apiKeyStatusText: some View {
        if saveStatus == .failed {
            Text(String(localized: "The key couldn't be saved to the keychain. Try again.", bundle: LanguageManager.appBundle))
        } else if saveStatus == .saved {
            Text(String(localized: "Key saved.", bundle: LanguageManager.appBundle))
        } else if saveStatus == .removed {
            Text(String(localized: "Key removed.", bundle: LanguageManager.appBundle))
        } else if hasExistingKey, let preview = keys.maskedPreview(for: provider.id) {
            Text(String(localized: "Currently saved: \(preview)", bundle: LanguageManager.appBundle))
        } else {
            Text("")
        }
    }

    private var keyUsageSection: some View {
        Section {
            ForEach(ProviderConsentSheet.dataUseNotes(for: provider.id), id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = provider.id.privacyPolicyURL {
                Link(String(localized: "\(provider.id.vendorName) privacy policy", bundle: LanguageManager.appBundle), destination: url)
            }
        } header: {
            Text(String(localized: "Where this key is used", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(localized: "Your data and questions are sent to \(provider.id.vendorName) when you select a \(provider.id.displayName) model. Once you've agreed to share with it, Flo can also send it a turn while another model is selected: a question asked while Apple Intelligence is selected (voice, actions, Auto or Deep routing), or a retry when the selected model fails. Emuqu does not see, log, or modify what \(provider.id.vendorName) does with that data or what it sends back.", bundle: LanguageManager.appBundle))
        }
    }
}
