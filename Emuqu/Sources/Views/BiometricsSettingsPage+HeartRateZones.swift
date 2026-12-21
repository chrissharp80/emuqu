// The biometrics form's heart-rate sections: the zones mode, max HR, resting HR
// and LTHR, each with its field, input row and footer.

import SwiftUI

extension BiometricsSettingsPage {
    /// HR Zones mode (Auto / Manual):
    /// Auto: max HR from age (Tanaka), resting HR from the recordings'
    /// baseline. Manual: any of the values below overridden by hand.
    var hrZonesModeSection: some View {
        Section {
            HStack {
                Text(String(localized: "Mode", bundle: LanguageManager.appBundle))
                Spacer()
                Text(verbatim: zonesModeLabel)
                    .foregroundStyle(AppTheme.textSecondary)
                    .font(.subheadline)
            }
            Text(verbatim: zonesModeFooter)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        } header: {
            Text("HR Zones", bundle: LanguageManager.appBundle)
        } footer: {
            Text("Auto: max HR from your age, resting HR from your recordings. Manual: edit any value below — the override sticks until you clear it.", bundle: LanguageManager.appBundle)
        }
    }

    /// Max HR — workout zones + voice coach
    var maxHRSection: some View {
        Section {
            maxHRFields
        } header: {
            Text("Workout HR Zones", bundle: LanguageManager.appBundle)
        } footer: {
            maxHRFooter
        }
    }

    @ViewBuilder
    var maxHRFields: some View {
        maxHRRow

        if settingsManager.settings.maxHR != nil {
            Button(String(localized: "Use Age-Based Default", bundle: LanguageManager.appBundle)) {
                settingsManager.settings.maxHR = nil
            }
            .foregroundColor(.red)
        }
    }

    var maxHRRow: some View {
        HStack {
            // MARK: Max HR — workout zones + voice coach
            Text("Max Heart Rate", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                "\(settingsManager.settings.effectiveMaxHR)",
                value: clampedIntBinding(\.maxHR, range: Self.maxHRRange),
                format: .number
            )
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text("Maximum heart rate", bundle: LanguageManager.appBundle))
            .accessibilityHint(Text("Beats per minute, between 80 and 230", bundle: LanguageManager.appBundle))
            Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    var maxHRFooter: some View {
        let eff = settingsManager.settings.effectiveMaxHR
        // Same conditions as `effectiveMaxHR`: an entry under the 80 bpm
        // minimum is ignored there, so it is not captioned as the override.
        let src: String = {
            if let user = settingsManager.settings.maxHR, user >= MaxHeartRate.minimumUserEntered {
                return String(localized: "your override", bundle: LanguageManager.appBundle)
            }
            if settingsManager.settings.birthday != nil {
                return String(localized: "208 − 0.7 × age", bundle: LanguageManager.appBundle)
            }
            return String(localized: "default (no age set)", bundle: LanguageManager.appBundle)
        }()
        Text("Used for workout zones and the voice coach. Current effective max: \(eff) bpm (\(src)). Set your actual max if you know it — otherwise 208 − 0.7 × age is a rough estimate.", bundle: LanguageManager.appBundle)
    }

    /// Resting HR — Karvonen / HRR denominator
    var restingHRSection: some View {
        Section {
            restingHRFields
        } header: {
            Text("Resting Heart Rate", bundle: LanguageManager.appBundle)
        } footer: {
            restingHRFooter
        }
    }

    @ViewBuilder
    var restingHRFields: some View {
        restingHRRow

        if settingsManager.settings.userRestingHR != nil {
            Button(String(localized: "Use Auto-Tracked Baseline", bundle: LanguageManager.appBundle)) {
                settingsManager.settings.userRestingHR = nil
            }
            .foregroundColor(.red)
        }
    }

    var restingHRRow: some View {
        HStack {
            Text("Resting Heart Rate", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                // MARK: Resting HR — Karvonen / HRR denominator
                "\(settingsManager.settings.effectiveRestingHR)",
                value: clampedIntBinding(\.userRestingHR, range: Self.restingHRRange),
                format: .number
            )
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text("Resting heart rate", bundle: LanguageManager.appBundle))
            .accessibilityHint(Text("Beats per minute, between 30 and 110", bundle: LanguageManager.appBundle))
            Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    var restingHRFooter: some View {
        let eff = settingsManager.settings.effectiveRestingHR
        // Same conditions as `effectiveRestingHR`: an override under 30 and a
        // baseline of 30 or less are ignored there.
        let src: String = {
            if let user = settingsManager.settings.userRestingHR, user >= 30 {
                return String(localized: "your override", bundle: LanguageManager.appBundle)
            }
            if let baseline = settingsManager.settings.baselineHR, baseline > 30 {
                return String(localized: "HRV-derived baseline", bundle: LanguageManager.appBundle)
            }
            return String(localized: "60 bpm default", bundle: LanguageManager.appBundle)
        }()
        Text("Feeds TRIMP and heart-rate-reserve load math. Workout zones are a share of max HR and don't use it. Current effective resting: \(eff) bpm (\(src)). A lab or watch nightly-low value is typically more accurate than the HRV-derived baseline.", bundle: LanguageManager.appBundle)
    }

    /// LTHR — Banister TRIMP + heart-rate load anchor
    var lthrSection: some View {
        Section {
            lthrFields
        } header: {
            Text("Lactate Threshold HR", bundle: LanguageManager.appBundle)
        } footer: {
            lthrFooter
        }
    }

    @ViewBuilder
    var lthrFields: some View {
        lthrRow

        if settingsManager.settings.lactateThresholdHR != nil {
            Button(String(localized: "Use 0.88 × Max Default", bundle: LanguageManager.appBundle)) {
                settingsManager.settings.lactateThresholdHR = nil
            }
            .foregroundColor(.red)
        }
    }

    var lthrRow: some View {
        HStack {
            Text("Lactate Threshold HR", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                // MARK: LTHR — Banister TRIMP + heart-rate load anchor
                "\(settingsManager.settings.effectiveLTHR)",
                value: clampedIntBinding(\.lactateThresholdHR, range: Self.lthrRange),
                format: .number
            )
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text("Lactate threshold heart rate", bundle: LanguageManager.appBundle))
            .accessibilityHint(Text("Beats per minute, between 80 and 220", bundle: LanguageManager.appBundle))
            Text(String(localized: "bpm", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    var lthrFooter: some View {
        let eff = settingsManager.settings.effectiveLTHR
        // An override under the 80 bpm minimum is ignored by `effectiveLTHR`.
        let hasOverride = (settingsManager.settings.lactateThresholdHR ?? 0) >= MaxHeartRate.minimumUserEntered
        let src: String = hasOverride
            ? String(localized: "your override", bundle: LanguageManager.appBundle)
            : String(localized: "0.88 × max HR", bundle: LanguageManager.appBundle)
        Text("Normalizes Banister TRIMP and heart-rate-based training load. Current effective LTHR: \(eff) bpm (\(src)). Friel test: 30-min solo time trial; mean HR over the final 20 min = LTHR. The Fitness tab also surfaces an α1-derived AeT after aerobic workouts as a rough field proxy.", bundle: LanguageManager.appBundle)
    }
}
