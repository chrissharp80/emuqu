// The biometrics form's functional threshold power section: its fields, input
// row and footer.

import SwiftUI

extension BiometricsSettingsPage {
    var functionalThresholdPowerSection: some View {
        Section {
            functionalThresholdPowerFields
        } header: {
            Text(String(localized: "Functional Threshold Power", bundle: LanguageManager.appBundle))
        } footer: {
            functionalThresholdPowerFooter
        }
    }

    @ViewBuilder
    var functionalThresholdPowerFields: some View {
        functionalThresholdPowerRow
        HStack {
            Text("Cycling FTP", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                "—",
                value: clampedIntBinding(\.cyclingFTPWatts, range: Self.ftpRange),
                format: .number
            )
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text("Cycling FTP in watts", bundle: LanguageManager.appBundle))
            Text(String(localized: "W", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    var functionalThresholdPowerRow: some View {
        HStack {
            Text("Running FTP", bundle: LanguageManager.appBundle)
            Spacer()
            TextField(
                "—",
                value: clampedIntBinding(\.runningFTPWatts, range: Self.ftpRange),
                format: .number
            )
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 60)
            .focused($isNumericFieldFocused)
            .accessibilityLabel(Text("Running FTP in watts", bundle: LanguageManager.appBundle))
            Text(String(localized: "W", bundle: LanguageManager.appBundle))
                .foregroundColor(AppTheme.textSecondary)
        }
    }

    @ViewBuilder
    var functionalThresholdPowerFooter: some View {
        Text(String(localized: "Anchors power-based training load, intensity factor, and power zones for sessions where a power meter is connected (Stryd for run, CPS/FTMS for bike). Field test: 20-min all-out time trial → take 95 % of average power. It's a maximal effort: do it only if you're healthy and used to hard training, and ask a doctor first if you're unsure. Running FTP is typically 5–15 % higher than cycling FTP for the same person, so set them separately. When unset, normalized power is still recorded; only the FTP-anchored derivations stay blank.", bundle: LanguageManager.appBundle))
    }
}
