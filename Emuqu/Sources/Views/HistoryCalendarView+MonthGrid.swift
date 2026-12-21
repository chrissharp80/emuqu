// The month grid: weekday row, day cells, weekly totals, cell colors and
// each cell's spoken label.

import SwiftUI

@MainActor
extension HistoryCalendarView {
    /// Sunday-first one-letter weekday names in the app language, matching
    /// the Sun–Sat grid.
    /// Read from `LocalizedDateFormat`'s per-locale cached formatter (any
    /// template carries the locale's symbols), so no formatter is built.
    private static var weekdaySymbols: [String] {
        LocalizedDateFormat.formatter(template: "EEEEE").veryShortStandaloneWeekdaySymbols
    }

    var weekdayRow: some View {
        // 8 columns: Sun–Sat (7) + weekly total label (1)
        let cols = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        return HStack(spacing: 4) {
            weekdaySymbolGrid(cols)
            // Weekly-total column header
            Text(verbatim: String(localized: "Wk", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .frame(width: 40)
                .padding(.vertical, 4)
        }
    }

    private func weekdaySymbolGrid(_ cols: [GridItem]) -> some View {
        LazyVGrid(columns: cols, spacing: 0) {
            weekdaySymbolCells
        }
    }

    private var weekdaySymbolCells: some View {
        let symbols = Self.weekdaySymbols
        return ForEach(0 ..< 7, id: \.self) { i in
            Text(verbatim: symbols[i])
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
    }

    var monthGrid: some View {
        let weeks = memoizedWeeks
        let dayCols = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        return VStack(spacing: 4) {
            weekRows(weeks, dayCols: dayCols)
        }
    }

    private func weekRows(_ weeks: [WeekRow], dayCols: [GridItem]) -> some View {
        ForEach(weeks, id: \.weekStart) { week in
            weekRow(week, dayCols: dayCols)
        }
    }

    private func weekRow(_ week: WeekRow, dayCols: [GridItem]) -> some View {
        HStack(spacing: 4) {
            dayCells(week, dayCols: dayCols)
            weeklyTotalCell(week.totalLoad)
        }
    }

    private func dayCells(_ week: WeekRow, dayCols: [GridItem]) -> some View {
        LazyVGrid(columns: dayCols, spacing: 0) {
            dayCellRow(week)
        }
    }

    private func dayCellRow(_ week: WeekRow) -> some View {
        ForEach(week.days, id: \.date) { day in
            dayCell(day)
        }
    }

    /// Consolidated calendar: the cell carries BOTH objective load
    /// and subjective feeling, rather than a tiny load-only
    /// calendar AND a separate big non-interactive "how you felt" heatmap.
    /// Load fills the cell (intensity by colour), morning feeling shows as
    /// a small dot in the top-right corner. One calendar. Tappable. Both
    /// signals.
    ///
    /// Only the visible month's days open a sheet. The dimmed leading and
    /// trailing days of the neighbouring months are context only: their load
    /// is not in the weekly total, they cannot be tapped, and VoiceOver skips
    /// them, so every day it reads belongs to the month in the header.
    private func dayCell(_ day: DayCell) -> some View {
        let opensSheet = day.inVisibleMonth && !day.sessions.isEmpty
        return Button {
            guard opensSheet else { return }
            selectedDaySheet = DaySheetIdentity(date: day.date, sessions: day.sessions)
        } label: {
            ZStack(alignment: .topTrailing) {
                dayCellTile(day)
                feelingDot(day)
            }
        }
        .buttonStyle(.plain)
        .disabled(!opensSheet)
        .accessibilityLabel(accessibilityLabel(for: day))
        .accessibilityHidden(!day.inVisibleMonth)
    }

    private func dayCellTile(_ day: DayCell) -> some View {
        let isToday = Calendar.current.isDate(day.date, inSameDayAs: currentDate())
        return VStack(spacing: 3) {
            Text(verbatim: "\(Calendar.current.component(.day, from: day.date))")
                .scaledFont(size: 13, weight: isToday ? .bold : .semibold)
                .foregroundStyle(dayNumberColor(inMonth: day.inVisibleMonth, isToday: isToday))
            loadNumber(day)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(cellBackground(for: day.totalLoad, inMonth: day.inVisibleMonth))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isToday ? AppTheme.primary : .clear, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder
    private func loadNumber(_ day: DayCell) -> some View {
        if day.totalLoad > 0 {
            Text(verbatim: "\(Int(day.totalLoad.rounded()))")
                .scaledFont(size: 11, weight: .semibold, monospacedDigit: true)
                .foregroundStyle(loadNumberColor(load: day.totalLoad, inMonth: day.inVisibleMonth))
        } else {
            Spacer().frame(height: 14)
        }
    }

    @ViewBuilder
    private func feelingDot(_ day: DayCell) -> some View {
        if let feelingTint = HistoryCalendarView.feelingColor(day.morningFeeling), day.inVisibleMonth {
            Circle()
                .fill(feelingTint)
                .frame(width: 8, height: 8)
                .padding(4)
        }
    }

    /// Color for the morning-feeling dot, on the
    /// scale the "how you felt" heatmap used so the user's mental
    /// model carries over: green = great, amber = neutral,
    /// red = struggling. Nil → no dot (no rating logged that day).
    private static func feelingColor(_ feeling: Int?) -> Color? {
        guard let f = feeling else { return nil }
        switch f {
        case 5: return AppTheme.wongOptimal
        case 4: return AppTheme.wongOptimal.opacity(0.7)
        case 3: return AppTheme.wongGood
        case 2: return AppTheme.wongCaution
        case 1: return AppTheme.wongAttention
        default: return nil
        }
    }

    private func weeklyTotalCell(_ total: Double) -> some View {
        VStack(spacing: 0) {
            if total > 0 {
                Text(verbatim: "\(Int(total.rounded()))")
                    .scaledFont(size: 11, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                Text(verbatim: "—")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary.opacity(0.5))
            }
        }
        .frame(width: 40, height: 40)
        .background(AppTheme.sectionTint.opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func cellBackground(for load: Double, inMonth: Bool) -> Color {
        if !inMonth { return AppTheme.sectionTint.opacity(0.15) }
        guard load > 0 else { return AppTheme.sectionTint.opacity(0.3) }
        switch TrainingLoadBands.level(of: load) {
        case .light: return AppTheme.primary.opacity(0.12)
        case .moderate: return AppTheme.primary.opacity(0.28)
        case .heavy: return AppTheme.warning.opacity(0.35)
        case .veryHeavy: return AppTheme.alert.opacity(0.40)
        }
    }

    private func dayNumberColor(inMonth: Bool, isToday: Bool) -> Color {
        if !inMonth { return AppTheme.textTertiary.opacity(0.5) }
        if isToday { return AppTheme.primary }
        return AppTheme.textPrimary
    }

    private func loadNumberColor(load: Double, inMonth: Bool) -> Color {
        if !inMonth { return AppTheme.textTertiary.opacity(0.5) }
        return AppTheme.textSecondary
    }

    // From `LocalizedDateFormat`'s per-locale cache, so there is no
    // per-render DateFormatter churn: accessibilityLabel runs once per day
    // cell (~42/render).
    /// Day, month and year in the app language.
    private static var accessibilityDateFormatter: DateFormatter { LocalizedDateFormat.formatter(template: "yMMMd") }

    private func accessibilityLabel(for day: DayCell) -> String {
        let dateStr = Self.accessibilityDateFormatter.string(from: day.date)
        if day.sessions.isEmpty {
            return String(format: NSLocalizedString("%@, no sessions", bundle: LanguageManager.appBundle, comment: ""), dateStr)
        }
        let count = day.sessions.count
        let load = Int(day.totalLoad.rounded())
        let sessions = String(localized: "\(count) sessions", bundle: LanguageManager.appBundle)
        let loadText = String(localized: "\(load) LOAD", bundle: LanguageManager.appBundle)
        let label = String(localized: "\(dateStr), \(sessions), \(loadText). Double tap to open.", bundle: LanguageManager.appBundle)
        guard let feeling = Self.feelingWord(day.morningFeeling) else { return label }
        return label + " " + String(localized: "Morning feeling: \(feeling)", bundle: LanguageManager.appBundle)
    }

    /// The feeling dot's meaning in words, so it isn't carried by colour alone.
    private static func feelingWord(_ feeling: Int?) -> String? {
        let bundle = LanguageManager.appBundle
        switch feeling {
        case 1: return String(localized: "Terrible", bundle: bundle)
        case 2: return String(localized: "Poor", bundle: bundle)
        case 3: return String(localized: "OK", bundle: bundle)
        case 4: return String(localized: "Felt good", bundle: bundle)
        case 5: return String(localized: "Great", bundle: bundle)
        default: return nil
        }
    }
}
