// Builds the visible month from the sessions: the grid's days and weeks,
// each day's load and feeling, and the month's totals.

import SwiftUI

@MainActor
extension HistoryCalendarView {
    struct DayCell {
        let date: Date
        let inVisibleMonth: Bool
        let totalLoad: Double
        let sessions: [HRVSession]
        /// Morning-feeling rating (1–5) for the overnight
        /// session that ANCHORS this calendar day, or nil when no
        /// overnight session was logged that day. Drives the small
        /// colored dot in the top-right corner of the cell so the
        /// calendar carries both objective load (cell fill) and
        /// subjective feeling (corner dot) without the user needing
        /// to scroll between two surfaces.
        let morningFeeling: Int?
    }

    struct WeekRow {
        let weekStart: Date
        let days: [DayCell]
        let totalLoad: Double
    }

    struct MonthStats {
        let totalLoad: Double
        let sessionCount: Int
    }

    var monthStats: MonthStats {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: visibleMonth)
        let sessionsInMonth = allSessions.filter { session in
            Self.isIn(month: comps, date: Self.calendarDay(of: session, cal: cal), cal: cal)
        }
        let ftp = loadAnchors
        let heartRate = heartRateAnchors
        let total = sessionsInMonth.reduce(0.0) { acc, s in
            acc + (s.workoutMetadata?.preferredTrainingLoad(ftp: ftp, heartRate: heartRate)?.value ?? 0)
        }
        return MonthStats(totalLoad: total, sessionCount: sessionsInMonth.count)
    }

    func monthWeeks() -> [WeekRow] {
        let cal = Calendar.current
        let monthStart = visibleMonth
        let comps = cal.dateComponents([.year, .month], from: monthStart)
        let cells = Self.gridCells(cal: cal, monthStart: monthStart)
        // Group sessions by day for O(1) lookup as we build cells.
        let sessionsByDay: [Date: [HRVSession]] = Dictionary(
            grouping: allSessions,
            by: { Self.calendarDay(of: $0, cal: cal) }
        )
        var weeks: [WeekRow] = []
        for weekIdx in stride(from: 0, to: cells.count, by: 7) {
            let weekDates = Array(cells[weekIdx ..< min(weekIdx + 7, cells.count)])
            weeks.append(weekRow(dates: weekDates, cal: cal, comps: comps, sessionsByDay: sessionsByDay, monthStart: monthStart))
        }
        return weeks
    }

    /// The month's days, preceded by the previous month's days back to Sunday
    /// and followed by the next month's days up to Saturday. Padding only
    /// completes the row holding the month's last day, so every row holds an
    /// in-month date: four to six rows, never a phantom week.
    private static func gridCells(cal: Calendar, monthStart: Date) -> [Date] {
        let range = cal.range(of: .day, in: .month, for: monthStart) ?? 1 ..< 32
        let leading = cal.component(.weekday, from: monthStart) - 1 // 1 = Sunday
        var cells: [Date] = []
        for offset in -leading ..< range.count {
            if let d = cal.date(byAdding: .day, value: offset, to: monthStart) {
                cells.append(d)
            }
        }
        // Pad to a multiple of 7 to fill the trailing row.
        while cells.count % 7 != 0 {
            guard let last = cells.last, let next = cal.date(byAdding: .day, value: 1, to: last) else { break }
            cells.append(next)
        }
        return cells
    }

    /// The calendar day a reading belongs to (`SessionDay`).
    static func calendarDay(of session: HRVSession, cal: Calendar) -> Date {
        cal.startOfDay(for: SessionDay.date(of: session))
    }

    private static func isIn(month comps: DateComponents, date: Date, cal: Calendar) -> Bool {
        let dc = cal.dateComponents([.year, .month], from: date)
        return dc.year == comps.year && dc.month == comps.month
    }

    private func weekRow(dates: [Date], cal: Calendar, comps: DateComponents, sessionsByDay: [Date: [HRVSession]], monthStart: Date) -> WeekRow {
        var weekDays: [DayCell] = []
        var weekTotal: Double = 0
        let anchors = (ftp: loadAnchors, heartRate: heartRateAnchors)
        for date in dates {
            let day = cal.startOfDay(for: date)
            let cell = Self.dayCellFor(day: day, inMonth: Self.isIn(month: comps, date: day, cal: cal), sessions: sessionsByDay[day] ?? [], anchors: anchors)
            if cell.inVisibleMonth { weekTotal += cell.totalLoad }
            weekDays.append(cell)
        }
        return WeekRow(weekStart: dates.first ?? monthStart, days: weekDays, totalLoad: weekTotal)
    }

    /// The FTPs and heart-rate anchors a day's loads are scored with.
    private typealias LoadAnchors = (ftp: TrainingLoadPrecedence.FTPAnchors, heartRate: TrainingLoadSeries.HeartRateAnchors)

    /// Pick the overnight session's morningFeeling for this day
    /// (naps / quick checks don't count). First overnight wins on
    /// multi-session days.
    private static func dayCellFor(day: Date, inMonth: Bool, sessions: [HRVSession], anchors: LoadAnchors) -> DayCell {
        let dayLoad = sessions.reduce(0.0) { acc, s in
            acc + (s.workoutMetadata?.preferredTrainingLoad(ftp: anchors.ftp, heartRate: anchors.heartRate)?.value ?? 0)
        }
        return DayCell(
            date: day,
            inVisibleMonth: inMonth,
            totalLoad: dayLoad,
            sessions: sessions,
            morningFeeling: sessions.first(where: { $0.sessionType == .overnight })?.morningFeeling
        )
    }
}
