// How and when the daily morning report is delivered, and in which format.

import Foundation

extension UserSettings {
    enum DailyReportDelivery: String, Codable, CaseIterable {
        /// As soon as Apple Health records the end of sleep, with the
        /// fixed-time push as the fallback.
        case smart
        /// Fixed wall-clock time (`dailyReportFixedTime`).
        case fixed
    }

    /// `dailyReportFixedMinuteOfDay` as a `Date` for the time picker and the
    /// scheduler (only its hour and minute are meaningful).
    var dailyReportFixedTime: Date {
        get { Self.wallClockDate(minuteOfDay: dailyReportFixedMinuteOfDay) }
        set { dailyReportFixedMinuteOfDay = Self.minuteOfDay(newValue) }
    }

    enum DailyReportFormat: String, Codable, CaseIterable {
        /// "Recovery 38 · Easy Z2 today — body still digesting Tuesday's load."
        case full
        /// "Your recovery is in."
        case teaser
        /// Auto-pick: teaser until 30 nights, then full once the morning's
        /// feeling is given and the Lock Screen hides previews.
        case auto
    }
}
