// The live metrics formatted for the Watch's screen.

import Foundation
import os
import WatchKit

extension WatchSessionManager {
    /// "12:34" or "1:02:03", in the locale's digits (Arabic-Indic in Arabic),
    /// matching the neighbouring values that go through locale-aware formatters.
    var formattedElapsed: String {
        let pattern: Duration.TimeFormatStyle.Pattern = elapsedSeconds >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(elapsedSeconds).formatted(.time(pattern: pattern).locale(.current))
    }

    var alpha1Label: String {
        guard let alpha1 else { return "—" }
        return String(format: "%.2f", locale: .current, alpha1)
    }

    /// Distance formatted using the phone-provided unit preference.
    var distanceDisplay: String {
        guard distanceMeters > 0 else { return "—" }
        if unitsPreference == "imperial" {
            return Self.measurement(distanceMeters / 1609.344, UnitLength.miles, fractionDigits: 2)
        }
        return Self.measurement(distanceMeters / 1000, UnitLength.kilometers, fractionDigits: 2)
    }

    /// "—" until there is a climb to show, as distance shows "—" until there
    /// is distance; the phone sends 0 before any climb.
    var elevationDisplay: String {
        guard elevationGainMeters > 0 else { return "—" }
        if unitsPreference == "imperial" {
            return Self.measurement((elevationGainMeters * 3.28084).rounded(), UnitLength.feet, fractionDigits: 0)
        }
        return Self.measurement(elevationGainMeters.rounded(), UnitLength.meters, fractionDigits: 0)
    }

    var cadenceDisplay: String? {
        guard let c = cadenceSpm, c >= 1 else { return nil }
        return String(localized: "\(Int(c.rounded())) spm")
    }

    /// "1.23 km", "820 ft" with the unit symbol and decimal separator of the
    /// Watch's language. Always the unit given: the phone's units preference
    /// has already picked it.
    private static func measurement(_ value: Double, _ unit: Unit, fractionDigits: Int) -> String {
        let f = MeasurementFormatter()
        f.unitStyle = .medium
        f.unitOptions = .providedUnit
        f.numberFormatter.minimumFractionDigits = fractionDigits
        f.numberFormatter.maximumFractionDigits = fractionDigits
        return f.string(from: Measurement(value: value, unit: unit))
    }
}
