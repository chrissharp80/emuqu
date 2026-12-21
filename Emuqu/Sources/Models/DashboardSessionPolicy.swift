import Foundation

/// Pure session-selection policy for the v2 dashboard.
///
/// The quality-aware selection rules live here as clock-free, testable
/// functions rather than in `DashboardV2View`'s internals.
///
/// Inputs:
///   - `sessions` is the newest-first array MainTabView passes the dashboard
///     (the N-most-recent archive slice). Every `first { … }` rule below
///     depends on that ordering.
///   - `Calendar` and "now" are injected by the caller; nothing in this enum
///     reads `Date()`, `Calendar.current`, or any global state.
///
/// Regression coverage lives in `DashboardSessionPolicyTests`.
enum DashboardSessionPolicy {
    /// View-agnostic cell for the Recent strip. `DashboardV2View` maps this
    /// 1:1 onto `RecentStrip.Day` (a view-layer type this model file must
    /// not depend on).
    struct RecentDay: Equatable, Sendable {
        let date: Date
        let score: Int?
        let verdict: ScoreVerdict?
    }

    /// Cold-start SEED for the dashboard hero score, derived from the
    /// synchronously-loaded lightweight index (`SessionArchiveEntry`) so the
    /// ring isn't blank on first paint while the full sessions decrypt.
    ///
    /// Mirrors `latestOvernightComplete`'s quality gates on the entry's
    /// index-side mirrored fields — overnight, HRV-reliable (excludes
    /// `.insufficient`/`.preSleep`), and carries a frozen `recoveryScore` —
    /// with the same most-recent-night-then-longest-duration selection (the
    /// duration proxy is `endDate − date`, since the index has no cleanBeat /
    /// analysisResult). Returns the 0–100 display score, or nil when there's no
    /// scorable overnight yet or its score is not a finite number.
    ///
    /// This is intentionally a sibling of `latestOvernightComplete` (distinct
    /// input type, transient use) rather than a shared generic — the two never
    /// need to change together beyond the gate list mirrored above.
    static func latestOvernightScore(inEntries entries: [SessionArchiveEntry], calendar: Calendar) -> Int? {
        guard let score = latestScoredOvernightEntry(in: entries, calendar: calendar)?.recoveryScore else { return nil }
        return ScoreVerdict.shownScore(score * 10)
    }

    /// Cold-start SEED for the dashboard's non-hero summary (HRV chip, Sleep
    /// chip, Recent strip), from the synchronously-loaded index — the same idea
    /// as `latestOvernightScore` for the hero, so the whole summary paints on
    /// the first frame instead of only the ring. Every value is an exact index
    /// mirror; `sleepMinutes` is nil when the latest overnight carries no stage
    /// breakdown, so the chip shows "—" rather than a wrong duration.
    struct DashboardSeed: Equatable, Sendable {
        let hrvRmssdMs: Int?
        let sleepMinutes: Int?
        let recentDays: [RecentDay]
    }

    static func dashboardSummarySeed(inEntries entries: [SessionArchiveEntry], today: Date, calendar: Calendar) -> DashboardSeed {
        let latest = latestScoredOvernightEntry(in: entries, calendar: calendar)
        return DashboardSeed(
            hrvRmssdMs: latest?.meanRMSSD.map { Int($0.rounded()) },
            sleepMinutes: latest.flatMap { totalSleepMinutes(in: $0) },
            recentDays: recentDays(fromEntries: entries, today: today, calendar: calendar)
        )
    }

    /// The gate + selection `latestOvernightScore` and the summary seed share:
    /// the latest night's representative (`nightRepresentative`, the rule
    /// History folds a night by) among its reliable overnights that carry a
    /// frozen score.
    private static func latestScoredOvernightEntry(
        in entries: [SessionArchiveEntry], calendar: Calendar
    ) -> SessionArchiveEntry? {
        let overnight = entries.filter {
            $0.sessionType == .overnight && $0.isReliableForHRVAggregates && $0.recoveryScore != nil
        }
        let byNight = Dictionary(grouping: overnight) { calendar.startOfDay(for: SessionDay.date(of: $0)) }
        return byNight.keys.max().flatMap { night in
            byNight[night].flatMap(nightRepresentative(of:))
        }
    }

    private static func entryDuration(_ entry: SessionArchiveEntry) -> TimeInterval {
        (entry.endDate ?? entry.date).timeIntervalSince(entry.date)
    }

    /// The recording that stands for a night its `members` share: the one
    /// spanning the most of it. A resumed night's final session is
    /// re-anchored to the night's start and holds every segment's beats,
    /// while a paused segment keeps the partial score it was given at the
    /// pause. Ties break to the later end date, then the later start, then
    /// the scored member, so the choice does not depend on the order given.
    static func nightRepresentative(of members: [SessionArchiveEntry]) -> SessionArchiveEntry? {
        members.max { a, b in
            let spanA = entryDuration(a)
            let spanB = entryDuration(b)
            if spanA != spanB { return spanA < spanB }
            let aEnd = a.endDate ?? .distantPast
            let bEnd = b.endDate ?? .distantPast
            if aEnd != bEnd { return aEnd < bEnd }
            if a.date != b.date { return a.date < b.date }
            return (a.recoveryScore ?? -Double.infinity) < (b.recoveryScore ?? -Double.infinity)
        }
    }

    /// The newest night among `entries` (by start, which a resumed night's
    /// final session shares with the segment it was resumed from), as the
    /// recording that stands for it (`nightRepresentative`).
    static func newestNight(in entries: [SessionArchiveEntry]) -> SessionArchiveEntry? {
        guard let newest = entries.map(\.date).max() else { return nil }
        return nightRepresentative(of: entries.filter { $0.date == newest })
    }

    /// Deep + REM + core. Nil when the index carries no stage breakdown, so the
    /// chip shows "—" rather than a wrong duration.
    private static func totalSleepMinutes(in entry: SessionArchiveEntry) -> Int? {
        let total = (entry.deepSleepMinutes ?? 0) + (entry.remSleepMinutes ?? 0) + (entry.coreSleepMinutes ?? 0)
        return total > 0 ? total : nil
    }

    /// Index-mirror of `recentDays(from:today:calendar:)` for the cold-start
    /// seed, with the same day rules as `sessionForDay` (no workouts, no
    /// unreliable HRV, a reading that was analysed or scored, an overnight on
    /// its wake day, overnight preferred, then the longest) so the strip picks
    /// the same reading when the full sessions load. Uses the per-day
    /// `recoveryScore` the index carries; when the picked reading predates
    /// score-persistence its cell shows "—" until the full sessions load (the
    /// `readinessScore` fallback needs the full session).
    static func recentDays(fromEntries entries: [SessionArchiveEntry], today: Date, calendar: Calendar) -> [RecentDay] {
        let todayStart = calendar.startOfDay(for: today)
        var days: [RecentDay] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let entry = entryForDay(date, in: entries, calendar: calendar)
            let scoreInt = entry?.recoveryScore.flatMap { ScoreVerdict.shownScore($0 * 10) }
            let verdict = scoreInt.map { ScoreVerdict(score: Double($0)) }
            days.append(RecentDay(date: date, score: scoreInt, verdict: verdict))
        }
        return days
    }

    /// `sessionForDay` on the index: `isDayCandidate`'s gate (the index's
    /// `meanRMSSD` is present exactly when the session had an analysis
    /// result), overnight first, then the longest.
    private static func entryForDay(_ date: Date, in entries: [SessionArchiveEntry], calendar: Calendar) -> SessionArchiveEntry? {
        let candidates = entries.filter {
            $0.sessionType != .workout && ($0.meanRMSSD != nil || $0.recoveryScore != nil)
                && $0.isReliableForHRVAggregates && calendar.isDate(SessionDay.date(of: $0), inSameDayAs: date)
        }
        let overnights = candidates.filter { $0.sessionType == .overnight }
        if let best = overnights.max(by: { entryDuration($0) < entryDuration($1) }) { return best }
        return candidates.max(by: { entryDuration($0) < entryDuration($1) })
    }

    /// Most recent **overnight** session with an analysis result. The
    /// HRV chip uses this so a quick mid-day exercise capture (a 2-5
    /// min session with very different physiology — depressed RMSSD
    /// because the user is mid-effort) doesn't dominate the dashboard
    /// for the rest of the day. The morning overnight value is
    /// the canonical "today's recovery HRV"; everything else is noise
    /// at this surface.
    ///
    /// Quality-aware selection. A naive `.first { … }`
    /// returns whichever overnight session happens to come first
    /// in the sorted array, so a short partial-backup recovery with the
    /// same `sessionType == .overnight && analysisResult != nil` shape as
    /// the real night could win just by being re-archived more recently.
    ///
    /// Rule: among overnight sessions that share a recovery
    /// night (keyed on the wake day, `SessionDay`;
    /// keying on the start day would put a night that began after midnight
    /// in the same group as the following night), pick
    /// the longest-duration one. Across DIFFERENT nights, the most recent
    /// night wins. Duration — not `cleanBeatCount`, which is the
    /// analysis window size (~400 beats whether the session is
    /// 22 min or 8 hours) — is the actual "is this a real
    /// overnight" signal.
    ///
    /// Never surface an untrustworthy-HRV reading as the
    /// canonical "today's recovery HRV". `.insufficient` (awake/too-short
    /// partial) and `.preSleep` (recording ended before sleep) both carry a
    /// non-representative RMSSD that must not headline the dashboard.
    static func latestOvernightComplete(in sessions: [HRVSession], calendar: Calendar) -> HRVSession? {
        let candidates = sessions.filter {
            $0.sessionType == .overnight && $0.analysisResult != nil && $0.isReliableForHRVAggregates
        }
        guard !candidates.isEmpty else { return nil }
        let byNight: [Date: [HRVSession]] = Dictionary(grouping: candidates) {
            calendar.startOfDay(for: SessionDay.date(of: $0))
        }
        guard let mostRecentNight = byNight.keys.max() else { return nil }
        let nightSessions = byNight[mostRecentNight] ?? []
        return nightSessions.max(by: { duration(of: $0) < duration(of: $1) })
    }

    /// `latestOvernightComplete` on the archive index, for paths that read
    /// `SessionArchiveEntry` (the voice shortcuts, the prompt's score line,
    /// the metrics verifier) so they name the same night's recording as the
    /// dashboard: the most recent wake day's longest reliable overnight. The
    /// index's `meanRMSSD` is present exactly when the session had an
    /// analysis result.
    static func latestOvernightComplete(inEntries entries: [SessionArchiveEntry], calendar: Calendar) -> SessionArchiveEntry? {
        let candidates = entries.filter {
            $0.sessionType == .overnight && $0.meanRMSSD != nil && $0.isReliableForHRVAggregates
        }
        let byNight = Dictionary(grouping: candidates) { calendar.startOfDay(for: SessionDay.date(of: $0)) }
        return byNight.keys.max().flatMap { night in
            byNight[night]?.max(by: { entryDuration($0) < entryDuration($1) })
        }
    }

    /// Most recent session with a sleep snapshot attached.
    ///
    /// Deliberately NOT gated on `isReliableForHRVAggregates`: sleep minutes are
    /// an independent HealthKit stream, valid even when the HRV *window* was too
    /// short to trust (`.insufficient`) or pre-sleep. A truly bogus sleep
    /// snapshot cannot attach at all — `fetchSleepData`'s plausibility
    /// choke point blocks a foreign-night block from a short clip — so this
    /// fallback surfaces real sleep rather than hiding it. (The HRV chip's
    /// primary source, `latestOvernightComplete`, IS gated.)
    static func latestWithSleep(in sessions: [HRVSession]) -> HRVSession? {
        sessions.first { $0.sleepSnapshot != nil }
    }

    /// Most recent session with a vitals snapshot attached. Like `latestWithSleep`,
    /// NOT gated on HRV reliability — resting HR / SpO₂ / temperature are
    /// independent of whether the HRV window was trustworthy.
    static func latestWithVitals(in sessions: [HRVSession]) -> HRVSession? {
        sessions.first { $0.vitalsSnapshot != nil && !($0.vitalsSnapshot?.isEmpty ?? true) }
    }

    /// Pick the day's representative reading. The strip is "did you take a
    /// reading on this day?" — so any session with a recovery score counts
    /// EXCEPT `.workout` (exercise-time captures, which can produce noisy
    /// 3 ms RMSSD readings mid-effort). When a day has both an overnight
    /// and a quick spot-check, prefer overnight as the canonical morning
    /// reading.
    ///
    /// An "overnight-only" rule
    /// is over-broad: it catches `.quick` (the Altini-style 5-minute morning
    /// spot check, which is the sanctioned alternative to
    /// overnight) as collateral damage, leaving days with a legitimate
    /// morning reading rendered as empty cells. The narrower exclude-
    /// `.workout` rule keeps exercise noise off the streak without
    /// dropping legitimate spot-checks.
    static func sessionForDay(_ date: Date, in sessions: [HRVSession], calendar: Calendar) -> HRVSession? {
        let candidates = sessions.filter { isDayCandidate($0, on: date, calendar: calendar) }
        let overnights = candidates.filter { $0.sessionType == .overnight }
        if let bestOvernight = overnights.max(by: { duration(of: $0) < duration(of: $1) }) {
            return bestOvernight
        }
        return candidates
            .filter { $0.sessionType != .overnight }
            .max(by: { duration(of: $0) < duration(of: $1) })
    }

    /// One overnight per night: of the overnights that land on the same day
    /// (`nightDay`), such as the two recordings of a night split by a strap
    /// restart, only the longest, the one `sessionForDay` would pick (the
    /// first of equals). Every other session is kept, in order. A trend or a
    /// night-to-night walk that counted both halves would count one night
    /// twice.
    static func oneOvernightPerNight(_ sessions: [HRVSession], calendar: Calendar) -> [HRVSession] {
        var longest: [Date: HRVSession] = [:]
        for session in sessions where session.sessionType == .overnight {
            let night = nightDay(of: session, calendar: calendar)
            if let kept = longest[night], duration(of: kept) >= duration(of: session) { continue }
            longest[night] = session
        }
        let kept = Set(longest.values.map(\.id))
        return sessions.filter { $0.sessionType != .overnight || kept.contains($0.id) }
    }

    /// The calendar day a session counts on (`SessionDay`: an overnight's wake
    /// time), at its start.
    static func nightDay(of session: HRVSession, calendar: Calendar) -> Date {
        calendar.startOfDay(for: SessionDay.date(of: session))
    }

    /// Light the dot for any real reading — one that has a live
    /// `analysisResult` OR a stored `recoveryScore`. Requiring
    /// `analysisResult` alone breaks restored devices: after an
    /// iCloud restore the index score comes back (History renders it) but
    /// the full session can rehydrate WITHOUT its analysisResult attached,
    /// so the strip's dots would stay blank while History shows the same
    /// readings. `recentDays` reads
    /// `recoveryScore ?? readinessScore`, and `recoveryScore` survives the
    /// restore, so admitting it here makes the strip agree with History.
    ///
    /// An untrustworthy-HRV reading must not fill a day cell. On
    /// a day with no real reading (e.g. the strap battery died), a paused
    /// pre-sleep partial would otherwise be the sole candidate and paint the
    /// slot with a bogus low score — and land on the WRONG day when its
    /// fabricated sleepEnd resolves to an adjacent night. Leave the cell empty.
    private static func isDayCandidate(_ session: HRVSession, on date: Date, calendar: Calendar) -> Bool {
        session.sessionType != .workout
            && (session.analysisResult != nil || session.recoveryScore != nil)
            && session.isReliableForHRVAggregates
            && calendar.isDate(SessionDay.date(of: session), inSameDayAs: date)
    }

    /// Quality-aware pick when multiple sessions land on
    /// the same day, such as a short partial-backup recovery and the real
    /// overnight. `.first(where:)` returns whichever is sorted first,
    /// usually the more recently re-archived partial. Dashboard tile,
    /// weekly strip cell, and the day-detail view (`onViewReport`) all
    /// route through THIS function.
    ///
    /// Rule: among overnight candidates, prefer the one with the
    /// longest recording duration. `cleanBeatCount` is not used: it is the
    /// ANALYSIS WINDOW size
    /// (~400 beats for any session that finds a usable window) —
    /// not the session total. Duration distinguishes a 22-min
    /// recovery from a 7-hour overnight unambiguously.
    private static func duration(of session: HRVSession) -> TimeInterval {
        let end = session.endDate ?? session.startDate
        return end.timeIntervalSince(session.startDate)
    }

    /// Last 7 readings. (7, not 30, honors the design
    /// contract — if 7 turns out to be too few in
    /// practice, the change is a one-line bump.)
    static func recentDays(from sessions: [HRVSession], today: Date, calendar: Calendar) -> [RecentDay] {
        let todayStart = calendar.startOfDay(for: today)
        var days: [RecentDay] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            let session = sessionForDay(date, in: sessions, calendar: calendar)
            // Prefer the composite recovery score; fall back to the
            // HRV-only readiness score so legacy sessions (where
            // recoveryScore wasn't populated even though the reading was
            // accepted) still surface a value rather than "—".
            let score10: Double? = session?.recoveryScore ?? session?.readinessScore
            let scoreInt = score10.flatMap { ScoreVerdict.shownScore($0 * 10) }
            let verdict = scoreInt.map { ScoreVerdict(score: Double($0)) }
            days.append(RecentDay(date: date, score: scoreInt, verdict: verdict))
        }
        return days
    }
}

// MARK: - When the score appears

/// The one rule for when the recovery score appears, counted in nights in the
/// personal baseline (`BaselineTracker.daysCollected`, at most one a night).
/// Help, onboarding, the manual and the dashboard all state it:
///
/// - From night 1: every screen shows the score and its verdict, with the
///   `ConfidencePip` beside it saying how far the baseline has come.
/// - Nights 1-3: the night is scored on general HRV thresholds; a night is
///   scored against the nights before it, and fewer than
///   `RecoveryBaselineStats.minimumDays` (3) give no personal baseline, so
///   no sentence about "your usual range" is shown (`subverdict`).
/// - From night 4: the score compares the night with the user's own baseline,
///   cautiously through the first week.
/// - From night 14: the baseline is provisional ("Provisional baseline").
/// - From night 28: the baseline counts as mature ("Full algorithm").
enum ScoreAppearancePolicy {
    /// Night the score first appears.
    static let scoreShownNights = 1
    /// First night scored against the user's own baseline.
    static let personalBaselineNights = BaselineTracker.RecoveryBaselineStats.minimumDays + 1
    /// Night the baseline counts as provisional rather than building.
    static let provisionalBaselineNights = 14
    /// Night the baseline counts as mature.
    static let fullBaselineNights = 28

    enum Stage: Equatable {
        case building, provisional, full
    }

    /// Whether the headline score and verdict are shown.
    static func showsScore(baselineNights: Int) -> Bool {
        baselineNights >= scoreShownNights
    }

    static func stage(baselineNights: Int) -> Stage {
        if baselineNights < provisionalBaselineNights { return .building }
        if baselineNights < fullBaselineNights { return .provisional }
        return .full
    }

    /// The line under the verdict word. The verdict's own line compares the
    /// night with "your usual range", which does not exist before
    /// `personalBaselineNights`; until then the line says the night was
    /// scored on general ranges. `nil` nights (a caller that cannot know)
    /// keep the verdict's line. `pushAllowed` is `TrainingAdviceGate.allowsHardDay`.
    static func subverdict(_ verdict: ScoreVerdict, baselineNights: Int?, pushAllowed: Bool) -> String {
        if let baselineNights, baselineNights < personalBaselineNights {
            return String(
                localized: "Scored on general HRV ranges until Emuqu has learned your baseline.",
                bundle: LanguageManager.appBundle
            )
        }
        return verdict.localizedSubverdict(pushAllowed: pushAllowed)
    }
}
