// The biometrics form's VO2max section: the Apple Health switch and its footer.

import SwiftUI

extension BiometricsSettingsPage {
    /// VO2max
    var vo2maxSection: some View {
        Section {
            vo2maxFields
        } header: {
            Text("Cardio Fitness", bundle: LanguageManager.appBundle)
        } footer: {
            vo2maxFooter
        }
    }

    @ViewBuilder
    var vo2maxFields: some View {
        Toggle(
            String(localized: "Apple Health VO2max", bundle: LanguageManager.appBundle),
            isOn: settingsBinding.useHealthKitVO2Max
        )
        .accessibilityHint(Text("Use Apple Health's estimated VO2max while the app's own estimate is still learning.", bundle: LanguageManager.appBundle))
    }

    @ViewBuilder
    var vo2maxFooter: some View {
        Text("The app estimates your VO2max from your workouts. Until that estimate has two weeks of workouts, this switch lets it use Apple Health's estimate instead. Add a lab or ramp test in the VO2max card's History and details.", bundle: LanguageManager.appBundle)
    }
}
