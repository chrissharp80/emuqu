// How the reports print a value they lack, a breathing rate and a duration,
// in the app's language.

import Foundation
import PDFKit
import UIKit

/// What a report prints for a value it does not have. A dash reads the same
/// in every language.
let reportMissingValue = "—"

/// "7.2 br/min" in the app's language.
func reportBreathsPerMinute(_ rate: Double) -> String {
    String(format: String(localized: "%.1f br/min", bundle: LanguageManager.appBundle), locale: LanguageManager.appLocale, rate)
}

/// "1h 23m" or "45m" in the app's language, or the missing-value dash.
func reportHoursMinutes(_ minutes: Int?) -> String {
    guard let minutes else { return reportMissingValue }
    return LocalizedDuration.hoursMinutes(minutes: minutes)
}
