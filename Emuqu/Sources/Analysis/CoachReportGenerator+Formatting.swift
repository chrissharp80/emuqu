// The numbers, distances and durations the Coach Report's sentences are
// built from, formatted in the app locale. `formatDistance` is also used by
// the workout recovery service.

import CoreLocation
import Foundation

extension CoachReportGenerator {
    static func decimal(_ value: Double, digits: Int, signed: Bool = false) -> String {
        value.formatted(
            .number.precision(.fractionLength(digits))
                .sign(strategy: signed ? .always() : .automatic)
                .locale(LanguageManager.appLocale)
        )
    }

    /// `value` is already a percentage (5.2 means 5.2 %).
    static func percent(_ value: Double, digits: Int = 1, signed: Bool = false) -> String {
        (value / 100).formatted(
            .percent.precision(.fractionLength(digits))
                .sign(strategy: signed ? .always() : .automatic)
                .locale(LanguageManager.appLocale)
        )
    }

    /// `UnitsPreference.formatDistance(meters:)` (`.auto` resolved against the
    /// locale, number and unit in the app language), or "—" without a
    /// positive distance.
    static func formatDistance(_ meters: Double?, units: UnitsPreference) -> String {
        guard let m = meters, m > 0 else { return "—" }
        return units.formatDistance(meters: m)
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}
