// The calendar's section and month headers, and stepping between months:
// the chevrons, the swipe target and the limits on how far each way.

import SwiftUI

@MainActor
extension HistoryCalendarView {
    var sectionHeader: some View {
        HStack {
            Image(systemName: "calendar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primary)
            Text(verbatim: String(localized: "History", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(verbatim: String(localized: "Tap a day for sessions", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    var monthHeader: some View {
        let stats = memoizedMonthStats
        return HStack(spacing: 12) {
            previousMonthButton

            monthTitleBlock(stats)

            nextMonthButton
        }
    }

    private var nextMonthButton: some View {
        Button {
            stepMonth(by: 1)
        } label: {
            Image(systemName: "chevron.forward")
                .font(.body.weight(.semibold))
                .foregroundStyle(canStepForward ? AppTheme.textPrimary : AppTheme.textTertiary.opacity(0.4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!canStepForward)
        .accessibilityLabel(String(localized: "Next month", bundle: LanguageManager.appBundle))
    }

    private func monthTitleBlock(_ stats: MonthStats) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: monthTitle(visibleMonth))
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)
            if stats.sessionCount > 0 {
                Text(verbatim: String(localized: "\(Int(stats.totalLoad.rounded())) LOAD", bundle: LanguageManager.appBundle) + " · "
                    + String(localized: "\(stats.sessionCount) sessions", bundle: LanguageManager.appBundle))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            } else {
                Text(verbatim: String(localized: "No sessions", bundle: LanguageManager.appBundle))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var previousMonthButton: some View {
        Button {
            stepMonth(by: -1)
        } label: {
            Image(systemName: "chevron.backward")
                .font(.body.weight(.semibold))
                .foregroundStyle(canStepBack ? AppTheme.textPrimary : AppTheme.textTertiary.opacity(0.4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!canStepBack)
        .accessibilityLabel(String(localized: "Previous month", bundle: LanguageManager.appBundle))
    }

    /// Holds the month the calendar opened on, so past midnight on the last
    /// day of a month the page stays where the user left it.
    func holdOpeningMonth() {
        if chosenMonth == nil { chosenMonth = visibleMonth }
    }

    private var canStepBack: Bool {
        let cal = Calendar.current
        guard let earliest = allSessions.map({ Self.calendarDay(of: $0, cal: cal) }).min() else { return false }
        let earliestMonth = Self.startOfMonth(earliest)
        return visibleMonth > earliestMonth
    }

    private var canStepForward: Bool {
        visibleMonth < Self.startOfMonth(currentDate())
    }

    /// One month back or forward (`delta` is -1 or 1), under the same rule as
    /// the chevrons: no further back than the earliest month with a reading
    /// (nowhere back when there is none), no further forward than this month.
    func stepMonth(by delta: Int) {
        if delta < 0, !canStepBack { return }
        if delta > 0, !canStepForward { return }
        guard let next = Calendar.current.date(byAdding: .month, value: delta, to: visibleMonth) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            chosenMonth = Self.startOfMonth(next)
        }
    }

    // From `LocalizedDateFormat`'s per-locale cache, like
    // `accessibilityDateFormatter`, so there is no per-render DateFormatter
    // churn: monthTitle runs once per render.
    /// Month and year in the selected language's order ("2026年9月", "September 2026").
    private static var monthTitleFormatter: DateFormatter { LocalizedDateFormat.formatter(template: "MMMMyyyy") }

    private func monthTitle(_ date: Date) -> String {
        Self.monthTitleFormatter.string(from: date)
    }
}
