// The biometrics form's home-address section: its fields and footer.

import SwiftUI

extension BiometricsSettingsPage {
    /// Home address — used by AI's "lead me home" routing
    /// Free-text address. Apple's CLGeocoder
    /// accepts loose phrasings ("123 Main St Springfield",
    /// "the house at the end of Pine Lane"). Stored only on
    /// device + iCloud sync (same as every other UserSettings
    /// field). Empty string == unset; the AI tool returns
    /// notRecorded with a hint until the user fills this in.
    var homeAddressSection: some View {
        Section {
            homeAddressFields
        } header: {
            Text("Home Address", bundle: LanguageManager.appBundle)
        } footer: {
            homeAddressFooter
        }
    }

    @ViewBuilder
    var homeAddressFields: some View {
        TextField(
            String(localized: "e.g. 123 Main St, Springfield IL", bundle: LanguageManager.appBundle),
            text: Binding(
                get: { settingsManager.settings.homeAddress ?? "" },
                set: { newValue in
                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    settingsManager.settings.homeAddress = trimmed.isEmpty ? nil : newValue
                }
            )
        )
        .textInputAutocapitalization(.words)
        .autocorrectionDisabled()
        .accessibilityLabel(Text("Home address", bundle: LanguageManager.appBundle))

        if settingsManager.settings.homeAddress != nil {
            Button(String(localized: "Clear", bundle: LanguageManager.appBundle)) {
                settingsManager.settings.homeAddress = nil
            }
            .foregroundColor(.red)
        }
    }

    @ViewBuilder
    var homeAddressFooter: some View {
        Text("Used when you ask the AI to 'lead me home' or 'route me back home'. Stored only on this device (and your iCloud, if sync is on). Apple's geocoder is forgiving — full street address, neighborhood + city, or even a landmark name will all work.", bundle: LanguageManager.appBundle)
    }
}
