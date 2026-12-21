// The Connected models section: one row per cloud provider with its key status.

import SwiftUI

extension AIAssistantSettingsPage {
    var connectedModelsSection: some View {
        Section {
            connectedModelsFields
        } header: {
            Text(String(localized: "Connected Models", bundle: LanguageManager.appBundle))
        } footer: {
            connectedModelsFooter
        }
    }

    @ViewBuilder
    var connectedModelsFields: some View {
        ForEach(registry.allProviders.filter(\.requiresKey), id: \.id) { provider in
            providerKeyRow(provider)
        }
    }

    /// Reads `refreshToken` so the row's key status redraws after a save or
    /// removal; the editor itself keeps its identity, so its "Key saved." /
    /// "Key removed." footer stays visible.
    func providerKeyRow(_ provider: AIProvider) -> some View {
        _ = refreshToken
        return NavigationLink {
            APIKeyEditorView(provider: provider, onChange: keysChanged)
        } label: {
            providerKeyRowLabel(provider)
        }
    }

    func providerKeyRowLabel(_ provider: AIProvider) -> some View {
        HStack(spacing: 10) {
            Image(systemName: provider.id.symbolName)
                .frame(width: 24)
                .foregroundStyle(Color.accentColor)
            providerKeyRowText(provider)
            Spacer()
        }
    }

    func providerKeyRowText(_ provider: AIProvider) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(provider.id.displayName)
                .font(.body)
            Text(keyStatus(for: provider))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    var connectedModelsFooter: some View {
        Text(String(localized: "Keys are stored in the iOS Keychain on this device only. They are never synced to iCloud and are sent only to the corresponding provider.", bundle: LanguageManager.appBundle))
    }

    func keyStatus(for provider: AIProvider) -> String {
        if let preview = dependencies.providers.apiKeyStore.maskedPreview(for: provider.id) {
            return String(localized: "Connected · key \(preview)", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Not set up — tap to add a key", bundle: LanguageManager.appBundle)
    }
}
