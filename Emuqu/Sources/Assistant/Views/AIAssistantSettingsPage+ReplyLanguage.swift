// The reply language section and its toggle.

import SwiftUI

extension AIAssistantSettingsPage {
    /// Bilingual users on a non-English-locale phone
    /// (e.g. Japanese OS) sometimes prefer the AI in English.
    /// Without this toggle the AI mirrors device locale + the
    /// voice TTS / speech recognizer pick the OS language too.
    var languageSection: some View {
        languageToggle
    }

    var languageToggle: some View {
        Section {
            Toggle(isOn: Bindable(settingsManager).settings.forceAIEnglish) {
                languageToggleLabel
            }
        } header: {
            Text(String(localized: "Language", bundle: LanguageManager.appBundle))
        }
    }

    var languageToggleLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(localized: "Always respond in English", bundle: LanguageManager.appBundle))
                .font(.body)
            Text(String(localized: "Override the device language for AI conversations and voice. Useful if your phone is set to another language but you prefer the AI in English.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
