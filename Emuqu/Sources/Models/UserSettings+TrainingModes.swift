// Whether a training break, Comeback mode or an intentional-overreach block is
// in effect.

import Foundation

extension UserSettings {
    /// Whether Comeback mode is active today. Returns false (without
    /// clearing the date) once the window has passed.
    var isComebackModeActive: Bool {
        isComebackModeActive(on: Date())
    }

    /// Whether Comeback mode covered `date` (`ComebackMode.isActive`).
    func isComebackModeActive(on date: Date) -> Bool {
        ComebackMode.isActive(startedOn: comebackModeStartDate, on: date, calendar: Calendar.current)
    }

    /// Intentional overreach is on and its end date, if any, hasn't
    /// arrived yet.
    var isIntentionalOverreachInEffect: Bool {
        intentionalOverreachActive && (intentionalOverreachEndDate.map { Date() < $0 } ?? true)
    }

    /// Whether user is currently on a training break (within date range)
    var isOnTrainingBreak: Bool {
        guard let start = trainingBreakStartDate else { return false }
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let startDay = calendar.startOfDay(for: start)

        // Must be on or after start date
        guard today >= startDay else { return false }

        // If end date set, must be on or before end date
        if let end = trainingBreakEndDate {
            let endDay = calendar.startOfDay(for: end)
            return today <= endDay
        }

        return true // No end date = ongoing
    }
}
