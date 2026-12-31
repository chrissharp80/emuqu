// Unit symbols and measurements in the app language.

import CoreLocation
import SwiftUI

/// Unit symbols and measurements in the app language ("km", "mi", "ft",
/// "km/h", "kcal"), via `MeasurementFormatter` so no unit string needs a
/// catalog entry. Always the unit passed in: the caller has already applied
/// the user's units preference.
enum LocalizedUnit {
    static func symbol(_ unit: Unit) -> String {
        formatter(fractionDigits: 0).string(from: unit)
    }

    static func format(_ value: Double, _ unit: Unit, fractionDigits: Int = 0) -> String {
        formatter(fractionDigits: fractionDigits).string(from: Measurement(value: value, unit: unit))
    }

    private static func formatter(fractionDigits: Int) -> MeasurementFormatter {
        let f = MeasurementFormatter()
        f.locale = LanguageManager.appLocale
        f.unitStyle = .medium
        f.unitOptions = .providedUnit
        f.numberFormatter.locale = LanguageManager.appLocale
        f.numberFormatter.minimumFractionDigits = fractionDigits
        f.numberFormatter.maximumFractionDigits = fractionDigits
        return f
    }
}
