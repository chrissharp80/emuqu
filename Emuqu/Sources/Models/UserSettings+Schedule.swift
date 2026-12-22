// Wall-clock times the settings store as minutes after midnight, and the sleep
// schedule and merge gap derived from them.

import Foundation

extension UserSettings {
    /// `expectedBedtimeMinuteOfDay` as a `Date` for the time picker (only its
    /// hour and minute are meaningful): built in the current calendar on every
    /// read, so its hour and minute are always the stored clock time.
    var expectedBedtime: Date {
        get { Self.wallClockDate(minuteOfDay: expectedBedtimeMinuteOfDay) }
        set { expectedBedtimeMinuteOfDay = Self.minuteOfDay(newValue) }
    }

    /// Derived sleep schedule from bedtime + typical sleep hours.
    /// Use this everywhere instead of hardcoded clock assumptions.
    var sleepSchedule: SleepSchedule {
        SleepSchedule(
            bedtimeHour: expectedBedtimeMinuteOfDay / 60,
            bedtimeMinute: expectedBedtimeMinuteOfDay % 60,
            sleepHours: typicalSleepHours
        )
    }

    /// The effective merge gap in seconds. Returns 0 for off, 4.5h for default, or custom value.
    var effectiveMergeGapSeconds: TimeInterval {
        switch sessionMergeMode {
        case .off: 0
        case .defaultGap: 4.5 * 60 * 60
        case .custom: customMergeGapHours * 60 * 60
        }
    }

    /// Minutes after midnight of `date`'s hour and minute in the current
    /// calendar: how a time picker's `Date` is stored as a clock time.
    static func minuteOfDay(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// A `Date` whose hour and minute in the current calendar are
    /// `minuteOfDay`, for the pickers and the readers that take a `Date`.
    static func wallClockDate(minuteOfDay: Int) -> Date {
        let parts = DateComponents(hour: minuteOfDay / 60, minute: minuteOfDay % 60)
        return Calendar.current.date(from: parts) ?? Date()
    }
}
