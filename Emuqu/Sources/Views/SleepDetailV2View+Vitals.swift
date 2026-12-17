import SwiftUI

// The night's vitals on the Sleep page: their status and four values, opening
// the Vitals page for the night the page shows.

extension SleepDetailV2View {
    @ViewBuilder
    var vitalsRow: some View {
        if let v = effectiveVitals, !v.isEmpty {
            NavigationLink { vitalsDetail } label: { vitalsSummary(v) }
                .buttonStyle(.plain)
                .accessibilityHint(String(localized: "Opens the Vitals page", bundle: LanguageManager.appBundle))
                .accessibilityIdentifier("sleep.vitals")
        }
    }

    /// The Vitals page on the vitals this page shows.
    private var vitalsDetail: some View {
        VitalsDetailV2View(vitals: effectiveVitals, recentSessions: recentSessions, temperatureUnit: temperatureUnit)
    }

    private func vitalsSummary(_ v: RecoveryVitals) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            vitalsHeader(ContributorChip.VitalsStatus(v.status))
            vitalCells(v)
        }
    }

    private func vitalsHeader(_ status: ContributorChip.VitalsStatus) -> some View {
        HStack(spacing: 6) {
            Text(String(localized: "Vitals", bundle: LanguageManager.appBundle))
                .font(.system(size: dt11, weight: .semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .textCase(.uppercase)
                .tracking(0.5)
            Image(systemName: status.glyph)
                .font(.system(size: dt12, weight: .semibold))
                .foregroundStyle(status.color)
            Text(verbatim: status.word)
                .font(.system(size: dt13, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.system(size: dt12, weight: .semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func vitalCells(_ v: RecoveryVitals) -> some View {
        HStack(spacing: 8) {
            stat(label: String(localized: "Resp", bundle: LanguageManager.appBundle), value: v.respiratoryRate.map { String(format: "%.1f", locale: LanguageManager.appLocale, $0) } ?? "—", unit: String(localized: "br/min", bundle: LanguageManager.appBundle))
            stat(label: String(localized: "SpO₂", bundle: LanguageManager.appBundle), value: v.oxygenSaturation.map { String(Int($0.rounded())) } ?? "—", unit: "%")
            stat(label: String(localized: "Temp", bundle: LanguageManager.appBundle), value: tempDisplay(v.wristTemperatureDeviation))
            stat(label: String(localized: "Sleep HR", bundle: LanguageManager.appBundle), value: v.restingHeartRate.map { String(Int($0.rounded())) } ?? "—", unit: String(localized: "bpm", bundle: LanguageManager.appBundle))
        }
    }

    private func tempDisplay(_ celsius: Double?) -> String {
        guard let c = celsius else { return "—" }
        switch temperatureUnit {
        case .celsius: return String(format: "%+.1f°C", locale: LanguageManager.appLocale, c)
        case .fahrenheit: return String(format: "%+.1f°F", locale: LanguageManager.appLocale, c * 9 / 5)
        }
    }
}
