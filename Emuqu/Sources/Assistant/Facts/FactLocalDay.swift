// The local-day date format every by_date fact parameter uses.

import CoreLocation
import CoreMotion
import Foundation
import os

/// The `yyyy-MM-dd` format every `by_date` fact parameter and
/// `app.now.local_date` use. Pinned to en_US_POSIX and the Gregorian
/// calendar so a user on the Japanese or Buddhist calendar, or with
/// Arabic-Indic digits, still produces and parses a Gregorian date in
/// ASCII digits; the time zone is the device's, so the string names the
/// user's local day.
enum FactLocalDay {
    static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
