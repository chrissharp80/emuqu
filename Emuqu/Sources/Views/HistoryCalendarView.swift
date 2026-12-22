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
    @Environment(\.currentDate) var currentDate
    /// The month shown once the calendar has appeared or the user has stepped;
    /// before that, the month that contains today.
    @State var chosenMonth: Date?
    var visibleMonth: Date { chosenMonth ?? Self.startOfMonth(currentDate()) }
    @State var selectedDaySheet: DaySheetIdentity?

    // Memoized calendar grid + month stats. Without
    // these, `var monthGrid` and `var monthHeader` would recompute
    // `monthWeeks()` and `monthStats` on every SwiftUI body invalidation
    // (every parent-view recompose, scroll, archive bump): resolving every
    // workout's training load (sample sorts, settings reads), grouping every
    // session by day and re-allocating the cells. They are rebuilt only when
    // `visibleMonth` or the content of `allSessions` changes. Spotting that
    // change still hashes each session once per body evaluation, but only
    // stored scalars (`sessionsFingerprint`), never a resolved load.
    @State var memoizedWeeks: [WeekRow] = []
    @State var memoizedMonthStats: MonthStats = MonthStats(totalLoad: 0, sessionCount: 0)
    @State private var memoFingerprint: String = ""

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
    var loadAnchors: TrainingLoadPrecedence.FTPAnchors {
        .current(dependencies.app.settingsManager.settingsSnapshot)
    }

    /// The heart-rate anchors that put a TRIMP-scale load on the TSS scale.
    var heartRateAnchors: TrainingLoadSeries.HeartRateAnchors { WorkoutLoadRestingHR.anchors }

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

    static func startOfMonth(_ date: Date) -> Date {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: date)
        return cal.date(from: comps) ?? date
    }
}

// MARK: - Day-sheet identity

struct DaySheetIdentity: Identifiable {
    let date: Date
    let sessions: [HRVSession]
    var id: Date { date }
}
