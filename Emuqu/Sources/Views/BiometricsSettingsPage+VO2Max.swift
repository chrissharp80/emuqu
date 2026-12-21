// The biometrics form's VO2max section: its field, override row and footer.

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
        .accessibilityHint(Text("Use Apple Health's estimated VO2max when no override is set.", bundle: LanguageManager.appBundle))

        vo2maxOverrideRow

        if settingsManager.settings.vo2MaxOverride != nil {
            Button(String(localized: "Clear Override", bundle: LanguageManager.appBundle)) {
                settingsManager.settings.vo2MaxOverride = nil
            }
            .foregroundColor(.red)
        }
    }

    var vo2maxOverrideRow: some View {
        HStack {
            Text("VO2max Override", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                "",
                value: clampedDoubleBinding(\.vo2MaxOverride, range: Self.vo2MaxRange),
                format: .number
            )
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text("VO2 max override", bundle: LanguageManager.appBundle))
            .accessibilityHint(Text("Millilitres per kilogram per minute, between 10 and 100", bundle: LanguageManager.appBundle))
            Text(String(localized: "ml/kg/min", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    var vo2maxFooter: some View {
        Text("VO2max personalizes your age-adjusted HRV ranges. Override if you have a lab-tested value.", bundle: LanguageManager.appBundle)
    }
}
