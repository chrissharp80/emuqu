// The biometrics form's body-weight section: its field, input row and footer.

import SwiftUI

extension BiometricsSettingsPage {
    /// Body weight — calorie estimation
    /// Storage is always kg (formula uses kg and switching units
    /// shouldn't migrate stored values), but the input field
    /// displays + accepts lb when the user's units preference
    /// resolves to imperial. `bodyWeightDisplayBinding` does
    /// the conversion both ways so the user sees their familiar
    /// unit and the database stays kg-canonical.
    var bodyWeightSection: some View {
        Section {
            bodyWeightFields
        } header: {
            Text("Body Weight", bundle: LanguageManager.appBundle)
        } footer: {
            bodyWeightFooter
        }
    }

    @ViewBuilder
    var bodyWeightFields: some View {
        bodyWeightRow

        if settingsManager.settings.bodyWeightKg != nil {
            Button(String(localized: "Clear", bundle: LanguageManager.appBundle)) {
                settingsManager.settings.bodyWeightKg = nil
            }
            .foregroundColor(.red)
        }
    }

    /// Storage is always kg; the field displays and accepts lb when the units
    /// preference resolves to imperial. `bodyWeightDisplayBinding` converts both
    /// ways so the user sees a familiar unit and the database stays kg-canonical.
    var bodyWeightRow: some View {
        let isImperial = UnitsPreferenceStore.current.resolved == .imperial
        return HStack {
            Text("Body Weight", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                isImperial
                    ? "\(Int((settingsManager.settings.effectiveBodyWeightKg * 2.20462).rounded()))"
                    : "\(Int(settingsManager.settings.effectiveBodyWeightKg.rounded()))",
                value: bodyWeightDisplayBinding(isImperial: isImperial),
                format: .number
            )
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 70)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text(isImperial ? "Body weight in pounds" : "Body weight in kilograms", bundle: LanguageManager.appBundle))
            Text(isImperial ? "lb" : "kg", bundle: LanguageManager.appBundle)
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    var bodyWeightFooter: some View {
        let kg = settingsManager.settings.effectiveBodyWeightKg
        let lb = kg * 2.20462
        let source = settingsManager.settings.bodyWeightKg != nil
            ? String(localized: "your value", bundle: LanguageManager.appBundle)
            : String(localized: "75 kg default", bundle: LanguageManager.appBundle)
        Text("Used for calorie estimation via the Compendium of Physical Activities formula (METs × 3.5 × kg × min / 200). Current: \(Int(kg)) kg / \(Int(lb.rounded())) lb (\(source)).", bundle: LanguageManager.appBundle)
    }
}
