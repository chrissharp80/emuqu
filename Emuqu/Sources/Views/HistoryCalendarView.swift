import SwiftUI

/// Real monthly calendar tied to the user's history:
///   • Sun–Sat columns, real month grid
///   • Swipe / chevrons to scrub back to any month with data
///   • Each cell shows the day's preferred LOAD, whatever
///     WorkoutMetadata.preferredTrainingLoad resolves (its order lives in
///     TrainingLoadPrecedence.stored)
///   • Each reading sits on the day History lists it under: an overnight on
///     the morning it ended (`calendarDay(of:cal:)`), anything else on the
///     day it started
///   • Weekly totals to the right of every row
///   • Monthly total + session count in the header
///   • Tap a day with sessions → DaySummarySheet listing each
///     session's headline numbers; long-press a row to delete it
///
/// Data sources:
///   • `allSessions` — the lightweight session snapshot the
///     Trends tab already maintains. No re-fetching. Every archived reading
///     is counted and listed, segments of a split night included, so a
///     reading History folds into another row can still be found and
///     deleted here (see `onDelete`).
///   • `archiveSignal` — refreshes when any surface mutates
///     the archive so the calendar stays in sync.
@MainActor
struct HistoryCalendarView: View {
    let allSessions: [HRVSession]
    /// Delete a session from the day-summary sheet. The day sheet is where a
    /// bogus reading is often found, and a same-night collapse can hide its
    /// row in the flat History list entirely, so the calendar deletes too.
    /// Plumbed from `TrendsV2View`, which owns the collector.
    /// Returns whether the reading left the archive.
    var onDelete: (HRVSession) async -> Bool = { _ in false }

    @Environment(\.dependencies) private var dependencies

    /// Today, as the starting month and the ringed day count it.
    @Environment(\.currentDate) private var currentDate
    /// The month shown once the calendar has appeared or the user has stepped;
    /// before that, the month that contains today.
    @State private var chosenMonth: Date?
    private var visibleMonth: Date { chosenMonth ?? Self.startOfMonth(currentDate()) }
    @State private var selectedDaySheet: DaySheetIdentity?

    // Memoized calendar grid + month stats. Without
    // these, `var monthGrid` and `var monthHeader` would recompute
    // `monthWeeks()` and `monthStats` on every SwiftUI body invalidation
    // (every parent-view recompose, scroll, archive bump): resolving every
    // workout's training load (sample sorts, settings reads), grouping every
    // session by day and re-allocating the cells. They are rebuilt only when
    // `visibleMonth` or the content of `allSessions` changes. Spotting that
    // change still hashes each session once per body evaluation, but only
    // stored scalars (`sessionsFingerprint`), never a resolved load.
    @State private var memoizedWeeks: [WeekRow] = []
    @State private var memoizedMonthStats: MonthStats = MonthStats(totalLoad: 0, sessionCount: 0)
    @State private var memoFingerprint: String = ""

    /// Sunday-first one-letter weekday names in the app language, matching
    /// the Sun–Sat grid.
    /// Read from `LocalizedDateFormat`'s per-locale cached formatter (any
    /// template carries the locale's symbols), so no formatter is built.
    private static var weekdaySymbols: [String] {
        LocalizedDateFormat.formatter(template: "EEEEE").veryShortStandaloneWeekdaySymbols
    }

    // MARK: - Body

    var body: some View {
        withMonthSwipe(calendarCard)
    }

    @ViewBuilder
    private var calendarCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader
            monthHeader
            weekdayRow
            monthGrid
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.cardBackground)
        )
        .sheet(item: $selectedDaySheet) { item in
            DaySummarySheet(date: item.date, sessions: item.sessions, onDelete: onDelete)
        }
        .onAppear {
            holdOpeningMonth()
            rebuildMemoIfNeeded()
        }
        .onChange(of: visibleMonth) { _, _ in rebuildMemoIfNeeded() }
        .onChange(of: sessionsFingerprint) { _, _ in rebuildMemoIfNeeded() }
    }

    /// Horizontal swipe changes months. The chevrons stay for
    /// users who do not discover the gesture. The 80 pt threshold is roomy
    /// enough not to fight a vertical scroll intent from the outer ScrollView.
    ///
    /// Simultaneous, not exclusive: the enclosing ScrollView keeps vertical
    /// drags that start on the card.
    private func withMonthSwipe(_ content: some View) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        guard abs(value.translation.width) > 80,
                              abs(value.translation.width) > abs(value.translation.height) * 2
                        else { return }
                        if value.translation.width < 0 {
                            stepMonth(by: 1)
                        } else {
                            stepMonth(by: -1)
                        }
                    }
            )
    }

    /// Everything the grid and the day sheet show from each session, as the
    /// stored fields they come from. A re-analysis, a logged feeling, a sleep
    /// edit that moves a night's day, or a delete paired with a new arrival
    /// changes it even when the session count stays the same. The FTPs are
    /// in it because a power session stored without power TSS is scored
    /// against today's FTP, and the heart-rate anchors because a stored
    /// TRIMP is placed on the TSS scale at them.
    /// The FTPs every load on this screen is scored with.
    private var loadAnchors: TrainingLoadPrecedence.FTPAnchors {
        .current(dependencies.app.settingsManager.settingsSnapshot)
    }

    /// The heart-rate anchors that put a TRIMP-scale load on the TSS scale.
    private var heartRateAnchors: TrainingLoadSeries.HeartRateAnchors { WorkoutLoadRestingHR.anchors }

    private var sessionsFingerprint: Int {
        var hasher = Hasher()
        let ftp = loadAnchors
        hasher.combine(ftp.running)
        hasher.combine(ftp.cycling)
        hasher.combine(heartRateAnchors)
        for session in allSessions {
            Self.hashShownFields(of: session, into: &hasher)
        }
        return hasher.finalize()
    }

    private static func hashShownFields(of session: HRVSession, into hasher: inout Hasher) {
        hasher.combine(session.id)
        hasher.combine(session.sessionType)
        hasher.combine(session.startDate)
        hasher.combine(session.endDate)
        hasher.combine(session.sleepEndMs)
        hasher.combine(session.sleepSnapshot?.sleepEnd)
        hasher.combine(session.morningFeeling)
        hasher.combine(session.recoveryScore)
        hasher.combine(session.analysisResult?.timeDomain.rmssd)
        hasher.combine(session.analysisResult?.timeDomain.meanHR)
        if let meta = session.workoutMetadata { hashLoadInputs(of: meta, into: &hasher) }
    }

    /// The stored inputs of `TrainingLoadPrecedence.stored` and of the
    /// sheet's workout row, so a changed load is noticed without resolving it.
    private static func hashLoadInputs(of meta: WorkoutMetadata, into hasher: inout Hasher) {
        hasher.combine(meta.powerTSS)
        hasher.combine(meta.intensityFactor)
        hasher.combine(meta.normalizedPowerWatts)
        hasher.combine(meta.hrTSS)
        hasher.combine(meta.luciaTRIMP)
        hasher.combine(meta.extrapolatedTRIMP)
        hasher.combine(meta.samples?.count)
        hasher.combine(meta.distanceMeters)
        hasher.combine(meta.elevationGainMeters)
    }

    /// Rebuild the cached calendar grid + month stats when the fingerprint
    /// (visible month + session content) changes.
    private func rebuildMemoIfNeeded() {
        let fingerprint = "\(Int(visibleMonth.timeIntervalSinceReferenceDate))-\(sessionsFingerprint)"
        guard fingerprint != memoFingerprint else { return }
        memoFingerprint = fingerprint
        memoizedWeeks = monthWeeks()
        memoizedMonthStats = monthStats
    }

    // MARK: - Section header

    private var sectionHeader: some View {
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

    // MARK: - Month header

    private var monthHeader: some View {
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

    // MARK: - Weekday header row

    private var weekdayRow: some View {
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

    // MARK: - Month grid

    private var monthGrid: some View {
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

    // MARK: - Styling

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

    // MARK: - Data assembly

    private struct DayCell {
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

    private struct WeekRow {
        let weekStart: Date
        let days: [DayCell]
        let totalLoad: Double
    }

    private struct MonthStats {
        let totalLoad: Double
        let sessionCount: Int
    }

    private var monthStats: MonthStats {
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

    private func monthWeeks() -> [WeekRow] {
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
    private static func calendarDay(of session: HRVSession, cal: Calendar) -> Date {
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

    // MARK: - Navigation

    /// Holds the month the calendar opened on, so past midnight on the last
    /// day of a month the page stays where the user left it.
    private func holdOpeningMonth() {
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
    private func stepMonth(by delta: Int) {
        if delta < 0, !canStepBack { return }
        if delta > 0, !canStepForward { return }
        guard let next = Calendar.current.date(byAdding: .month, value: delta, to: visibleMonth) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            chosenMonth = Self.startOfMonth(next)
        }
    }

    private static func startOfMonth(_ date: Date) -> Date {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: date)
        return cal.date(from: comps) ?? date
    }

    // Both come from `LocalizedDateFormat`'s per-locale cache, so there is
    // no per-render DateFormatter churn: monthTitle runs once per render,
    // accessibilityLabel once per day cell (~42/render).
    /// Month and year in the selected language's order ("2026年9月", "September 2026").
    private static var monthTitleFormatter: DateFormatter { LocalizedDateFormat.formatter(template: "MMMMyyyy") }

    /// Day, month and year in the app language.
    private static var accessibilityDateFormatter: DateFormatter { LocalizedDateFormat.formatter(template: "yMMMd") }

    private func monthTitle(_ date: Date) -> String {
        Self.monthTitleFormatter.string(from: date)
    }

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

// MARK: - Day-summary sheet

private struct DaySheetIdentity: Identifiable {
    let date: Date
    let sessions: [HRVSession]
    var id: Date { date }
}

@MainActor
struct DaySummarySheet: View {
    let date: Date
    /// Local, mutable copy so a delete removes the row immediately — the parent
    /// passes a value snapshot and only reloads on the next archive signal.
    @State private var sessions: [HRVSession]
    let onDelete: (HRVSession) async -> Bool

    @HeapState private var pendingDelete: HRVSession?
    @State private var deleteFailed = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dependencies) private var dependencies

    /// The FTPs every load on this sheet is scored with.
    private var loadAnchors: TrainingLoadPrecedence.FTPAnchors {
        .current(dependencies.app.settingsManager.settingsSnapshot)
    }

    /// The heart-rate anchors that put a TRIMP-scale load on the TSS scale.
    private var heartRateAnchors: TrainingLoadSeries.HeartRateAnchors { WorkoutLoadRestingHR.anchors }

    init(date: Date, sessions: [HRVSession], onDelete: @escaping (HRVSession) async -> Bool) {
        self.date = date
        _sessions = State(initialValue: sessions)
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            withDeleteConfirmation(daySessionList)
        }
    }

    private var sessionStack: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerCard
            ForEach(sessions, id: \.id) { session in
                deletableSessionRow(session)
            }
        }
    }

    private func deletableSessionRow(_ session: HRVSession) -> some View {
        sessionRow(session)
            .contextMenu { deleteMenuButton(session) }
    }

    private var daySessionList: some View {
        ScrollView {
            sessionStack
                .padding(18)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle(Text(date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(LanguageManager.appLocale))))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { doneToolbarItem }
    }

    /// ScrollView rows cannot use `swipeActions` (List-only), so delete is
    /// exposed through a long-press context menu instead.
    private func deleteMenuButton(_ session: HRVSession) -> some View {
        Button(role: .destructive) {
            // ScrollView rows can't use swipeActions (List-only),
            // so expose delete via long-press context menu.
            pendingDelete = session
        } label: {
            Label(String(localized: "Delete Reading", bundle: LanguageManager.appBundle), systemImage: "trash")
        }
    }

    @ToolbarContentBuilder
    private var doneToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Done", bundle: LanguageManager.appBundle)) { dismiss() }
        }
    }

    private func withDeleteConfirmation(_ content: some View) -> some View {
        content
            .confirmationDialog(
                String(localized: "Delete this reading?", bundle: LanguageManager.appBundle),
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible
            ) {
                deleteConfirmationActions
            } message: {
                Text(String(localized: "This moves the reading to Trash. You can restore it from Settings.", bundle: LanguageManager.appBundle))
            }
            .alert(String(localized: "Couldn't delete this reading. Try again.", bundle: LanguageManager.appBundle), isPresented: $deleteFailed) {
                Button(String(localized: "OK", bundle: LanguageManager.appBundle), role: .cancel) {}
            }
    }

    @ViewBuilder
    private var deleteConfirmationActions: some View {
        Button(String(localized: "Delete", bundle: LanguageManager.appBundle), role: .destructive) {
            guard let session = pendingDelete else { return }
            pendingDelete = nil
            confirmDelete(session)
        }
        Button(String(localized: "Cancel", bundle: LanguageManager.appBundle), role: .cancel) {
            pendingDelete = nil
        }
    }

    /// The row only goes once the reading has actually left the archive.
    private func confirmDelete(_ session: HRVSession) {
        Task {
            guard await onDelete(session) else {
                deleteFailed = true
                return
            }
            sessions.removeAll { $0.id == session.id }
            if sessions.isEmpty { dismiss() }
        }
    }

    private var totalLoad: Double {
        let ftp = loadAnchors
        let heartRate = heartRateAnchors
        return sessions.reduce(0.0) { acc, s in
            acc + (s.workoutMetadata?.preferredTrainingLoad(ftp: ftp, heartRate: heartRate)?.value ?? 0)
        }
    }

    private var headerCard: some View {
        let dur = sessions.reduce(0.0) { acc, s in
            guard let end = s.endDate else { return acc }
            return acc + end.timeIntervalSince(s.startDate)
        }
        let durMin = Int(dur / 60)
        return HStack(spacing: 14) {
            loadStat
            Divider().frame(height: 36)
            sessionCountStat
            minutesStat(durMin)
            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.cardBackground)
        )
    }

    @ViewBuilder
    private func minutesStat(_ durMin: Int) -> some View {
        if durMin > 0 {
            Divider().frame(height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(durMin)")
                    .font(.title2.bold().monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: String(localized: "MINUTES", bundle: LanguageManager.appBundle))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    private var sessionCountStat: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(sessions.count)")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            // A column heading under the number, the same for every count:
            // picking SESSION or SESSIONS by hand would be wrong for any
            // language with more than two plural forms.
            Text(verbatim: String(localized: "SESSIONS", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private var loadStat: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(Int(totalLoad.rounded()))")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            Text(verbatim: String(localized: "LOAD", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    private func sessionRow(_ session: HRVSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sessionRowHeader(session)
            // Session-specific extra details inline so the user doesn't
            // need another tap to see the headline numbers.
            if let result = session.analysisResult, session.sessionType == .overnight {
                overnightDetailRow(session: session, result: result)
            }
            if let meta = session.workoutMetadata, session.sessionType == .workout {
                workoutDetailRow(meta: meta)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.cardBackground)
        )
    }

    private func sessionRowHeader(_ session: HRVSession) -> some View {
        let sport = session.workoutMetadata?.sport
        let isWorkout = session.sessionType == .workout
        return HStack(spacing: 10) {
            Image(systemName: Self.sessionIcon(session, sport: sport))
                .font(.title3)
                .foregroundStyle(isWorkout ? AppTheme.fitnessAccent : AppTheme.primary)
                .frame(width: 28)
            sessionRowTitle(session, sport: sport)
            Spacer()
            sessionRowLoad(session)
        }
    }

    private static func sessionTitle(_ session: HRVSession, sport: Sport?) -> String {
        if let sport { return sport.localizedName }
        if session.sessionType == .overnight { return String(localized: "Overnight HRV", bundle: LanguageManager.appBundle) }
        return String(localized: "Reading", bundle: LanguageManager.appBundle)
    }

    private static func sessionIcon(_ session: HRVSession, sport: Sport?) -> String {
        if let sport { return sport.icon }
        if session.sessionType == .overnight { return "moon.zzz.fill" }
        return "heart.fill"
    }

    private func sessionRowTitle(_ session: HRVSession, sport: Sport?) -> some View {
        let timeStr = LocalizedDateFormat.string(from: session.startDate, template: "jmm")
        let durSec = session.endDate.map { $0.timeIntervalSince(session.startDate) } ?? 0
        return VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: Self.sessionTitle(session, sport: sport))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
            // Locale-aware "min" abbreviation.
            Text(verbatim: "\(timeStr) · \(LocalizedDuration.minutes(Int(durSec / 60)))")
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    @ViewBuilder
    private func sessionRowLoad(_ session: HRVSession) -> some View {
        if let load = session.workoutMetadata?.preferredTrainingLoad(ftp: loadAnchors, heartRate: heartRateAnchors), load.value > 0 {
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: "\(Int(load.value.rounded()))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(AppTheme.textPrimary)
                Text(verbatim: sourceLabel(for: load.source))
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        }
    }

    private func overnightDetailRow(session: HRVSession, result: HRVAnalysisResult) -> some View {
        HStack(spacing: 14) {
            detailField(label: "RMSSD", value: "\(Int(result.timeDomain.rmssd.rounded())) ms")
            if let score = session.recoveryScore {
                detailField(label: String(localized: "Recovery", bundle: LanguageManager.appBundle), value: Self.recoveryText(score))
            }
            if result.recordingMeanHR > 0 {
                detailField(label: String(localized: "Mean HR", bundle: LanguageManager.appBundle), value: "\(Int(result.recordingMeanHR.rounded())) bpm")
            }
            Spacer()
        }
    }

    /// The 0-100 score the row shows, or a dash when the stored score is
    /// not a number.
    private static func recoveryText(_ score: Double) -> String {
        guard let composite = historyDisplayScore(score).composite else { return "—" }
        return "\(composite)"
    }

    /// Respects the user's units setting instead of hardcoding km/m.
    private func workoutDetailRow(meta: WorkoutMetadata) -> some View {
        let units = UnitsPreferenceStore.current.resolved
        return HStack(spacing: 14) {
            if let dist = meta.distanceMeters, dist > 0 {
                detailField(label: String(localized: "Distance", bundle: LanguageManager.appBundle), value: units.formatDistance(meters: dist))
            }
            if let np = meta.normalizedPowerWatts, np > 0 {
                detailField(label: "NP", value: "\(Int(np.rounded())) W")
            }
            if let gain = meta.elevationGainMeters, gain > 2 {
                detailField(label: String(localized: "Climb", bundle: LanguageManager.appBundle), value: units.formatElevation(meters: gain))
            }
            Spacer()
        }
    }

    private func detailField(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.textTertiary)
            Text(verbatim: value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// Coggan and Banister are the models' authors and HRSS / METs are unit
    /// names, the same in every language; only the estimate label translates.
    private func sourceLabel(for source: WorkoutMetadata.TrainingLoadSource) -> String {
        switch source {
        case .power: return "Coggan"
        case .hr: return "HRSS"
        case .mets: return "METs"
        case .banister: return "Banister"
        case .routeHistory: return String(localized: "est", bundle: LanguageManager.appBundle)
        }
    }
}
