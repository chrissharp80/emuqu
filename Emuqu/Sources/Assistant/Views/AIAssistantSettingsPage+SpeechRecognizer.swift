// The speech recognizer section and its picker.

import SwiftUI

extension AIAssistantSettingsPage {
    /// Speech-to-text provider toggle. Apple by
    /// default; WhisperKit is opt-in. Switching takes effect at
    /// the start of the NEXT voice session — an in-flight one
    /// keeps using whatever it started with.
    var speechRecognizerSection: some View {
        Section {
            speechRecognizerPicker
        } header: {
            Text(String(localized: "Speech recognizer", bundle: LanguageManager.appBundle))
        } footer: {
            Text(String(
                localized: "WhisperKit downloads a ~100 MB on-device model the first time it's used. After that it transcribes per-turn (no live partials) but handles wind / footfall noise better than Apple's default. Apple stays as the fallback if WhisperKit fails.",
                bundle: LanguageManager.appBundle
            ))
                .font(.footnote)
        }
    }

    /// Shows the recognizer a voice session would actually use
    /// (`STTProviderKind.effective`), so a stored WhisperKit preference that
    /// the app language filters out reads as Apple Speech selected rather
    /// than nothing selected. Picking an option stores it as the preference.
    var speechRecognizerPicker: some View {
        Picker(String(localized: "Speech recognizer", bundle: LanguageManager.appBundle), selection: effectiveSTTSelection) {
            ForEach(STTProviderKind.allCases.filter { $0.supports(languageCode: appLanguageCode) }) { kind in
                sttOptionLabel(kind)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private var effectiveSTTSelection: Binding<STTProviderKind> {
        Binding(
            get: { STTProviderKind.effective(preferred: settingsManager.settings.preferredSTTProvider, languageCode: appLanguageCode) },
            set: { settingsManager.settings.preferredSTTProvider = $0 }
        )
    }

    /// The app language's ISO 639 code. The recognizer picker leaves out
    /// recognizers that can't transcribe it (WhisperKit's English-only model).
    private var appLanguageCode: String? {
        LanguageManager.appLocale.language.languageCode?.identifier
    }

    func sttOptionLabel(_ kind: STTProviderKind) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kind.displayName).font(.body)
            Text(kind.subtitle).font(.caption).foregroundStyle(.secondary)
        }
        .tag(kind)
    }
}
