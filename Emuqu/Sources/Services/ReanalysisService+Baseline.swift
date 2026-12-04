import Foundation

// The nights a re-score compares a session with.
//
// `BaselineTracker` keeps only the newest `maxHistoricalPoints` nights, so
// for a night older than those its own window (the `recoveryWindowNights`
// nights before it) is no longer in the tracker. Scored against what the
// tracker still holds before it (few nights, or none), its HRV factor would
// fall to the absolute RMSSD bands and the night would be stamped with a
// no-baseline score it was never first given. Such a night's window is
// rebuilt from the archive by the tracker's own rules instead
// (`BaselineTracker.recoveryBaselineStats(rebuiltFrom:beforeNightOf:sleepSchedule:)`).

extension ReanalysisService {
    /// The baseline `session` is re-scored against: the nights before it,
    /// never its own (a reading is compared with the nights before it, never
    /// with itself). The tracker's stored nights when they are the whole
    /// window (`BaselineTracker.holdsRecoveryWindow`), else the window rebuilt
    /// from the archive. Nil when fewer than
    /// `RecoveryBaselineStats.minimumDays` nights came before it.
    ///
    /// Reanalysis selects the recovery window with the SAME rule as the
    /// initial ("morning") analyze: ranked against the rolling baseline, so a
    /// nil here would rank by raw RMSSD and pick a higher-HRV window than the
    /// morning did.
    func scoringBaseline(for session: HRVSession) -> BaselineTracker.RecoveryBaselineStats? {
        let schedule = settingsProvider().sleepSchedule
        let source = Self.baselineWindowSource(for: session, tracker: baselineTracker, archive: archive, sleepSchedule: schedule)
        guard case let .archive(candidates) = source else {
            return baselineTracker.recoveryBaselineStats(excludingNightOf: session, sleepSchedule: schedule)
        }
        let key = ArchivedBaselineMemo.Key(session: session, candidates: candidates, sleepSchedule: schedule)
        if let memo = archivedBaselineMemo.value(for: key) { return memo.stats }
        let stats = Self.rebuiltBaseline(for: session, candidates: candidates, in: archive, sleepSchedule: schedule)
        archivedBaselineMemo.store(stats, for: key)
        return stats
    }

    /// Rebuilds `session`'s archive window off the main actor when the
    /// re-score needs one, so the re-score's own reads of
    /// `scoringBaseline(for:)` find it ready instead of reading the archive
    /// on the main actor.
    func prepareScoringBaseline(for session: HRVSession) async {
        let schedule = settingsProvider().sleepSchedule
        let source = Self.baselineWindowSource(for: session, tracker: baselineTracker, archive: archive, sleepSchedule: schedule)
        guard case let .archive(candidates) = source else { return }
        let key = ArchivedBaselineMemo.Key(session: session, candidates: candidates, sleepSchedule: schedule)
        guard archivedBaselineMemo.value(for: key) == nil else { return }
        let archive = archive
        let stats = await Task.detached(priority: .userInitiated) {
            Self.rebuiltBaseline(for: session, candidates: candidates, in: archive, sleepSchedule: schedule)
        }.value
        archivedBaselineMemo.store(stats, for: key)
    }

    /// Whether a re-score of `session` keeps its stored score, breakdown and
    /// frozen readiness: no baseline can be built for its night (`baseline`
    /// is nil) and its stored score was scored against one. A no-baseline
    /// score would replace that baseline-relative score. A night first scored
    /// with no baseline (one of the user's first nights) is re-scored: the new
    /// score is the same kind, and it reads the night as it now stands, the
    /// user's sleep edit included.
    nonisolated static func keepsStoredScore(_ session: HRVSession, baseline: BaselineTracker.RecoveryBaselineStats?) -> Bool {
        guard baseline == nil, session.recoveryScore != nil, let stored = session.scoreBreakdown,
              !scoredWithoutBaseline(stored) else { return false }
        debugLog("[ReanalysisService] No baseline for the nights before \(session.id.uuidString.prefix(8)); keeping its stored score")
        return true
    }

    /// Whether `breakdown`'s HRV factor says it had no baseline. A breakdown
    /// stored before factors carried their facts says nothing, and reads as
    /// scored against one.
    nonisolated static func scoredWithoutBaseline(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown) -> Bool {
        let noBaseline: Set = [ScoreFactorFacts.Note.hrvNoBaseline.rawValue, ScoreFactorFacts.Note.hrvNoBaselineUsingReadiness.rawValue]
        return breakdown.factors.contains { $0.facts?.note.map(noBaseline.contains) ?? false }
    }

    /// Where the baseline `session` is scored against comes from: the
    /// tracker's stored nights when they are the night's whole window
    /// (`BaselineTracker.holdsRecoveryWindow`), else the archived candidates
    /// the window is rebuilt from. A re-score (`scoringBaseline`) and an
    /// import (`ImportScoring.baseline`) both decide by it.
    nonisolated static func baselineWindowSource(
        for session: HRVSession, tracker: BaselineTracker, archive: SessionArchive, sleepSchedule: SleepSchedule
    ) -> BaselineWindowSource {
        let candidates = archivedBaselineCandidates(before: session, in: archive, sleepSchedule: sleepSchedule)
        let oldest = candidates.last.map { sleepSchedule.nightKey(for: $0.date) }
        guard !tracker.holdsRecoveryWindow(forNightOf: session, sleepSchedule: sleepSchedule, oldestArchivedNight: oldest) else {
            return .tracker
        }
        return .archive(candidates)
    }

    /// The archived overnight sessions that may hold a baseline night before
    /// the night of `session`, newest first, by the index alone.
    nonisolated static func archivedBaselineCandidates(
        before session: HRVSession, in archive: SessionArchive, sleepSchedule: SleepSchedule
    ) -> [SessionArchiveEntry] {
        archive.store.entries
            .filter {
                $0.sessionType == .overnight && $0.isReliableForHRVAggregates
                    && sleepSchedule.isNight(of: $0.date, beforeNightOf: session.startDate)
            }
            .sorted { $0.date > $1.date }
    }

    /// The baseline rebuilt from `candidates`, read newest first until one
    /// more night than the window holds is in hand, so the window's oldest
    /// night is complete.
    nonisolated static func rebuiltBaseline(
        for session: HRVSession, candidates: [SessionArchiveEntry], in archive: SessionArchive, sleepSchedule: SleepSchedule
    ) -> BaselineTracker.RecoveryBaselineStats? {
        let sessions = windowSessions(from: candidates, sleepSchedule: sleepSchedule) {
            archive.retrieveLightweightOrLog($0, caller: "scoringBaseline")
        }
        return BaselineTracker.recoveryBaselineStats(rebuiltFrom: sessions, beforeNightOf: session, sleepSchedule: sleepSchedule)
    }

    /// The baseline candidates among `candidates` (newest first), loaded by
    /// `load` until one more night than the window holds is in hand.
    nonisolated static func windowSessions(
        from candidates: [SessionArchiveEntry], sleepSchedule: SleepSchedule, load: (UUID) -> HRVSession?
    ) -> [HRVSession] {
        var sessions: [HRVSession] = []
        var nights = Set<Date>()
        for entry in candidates {
            guard nights.count <= BaselineTracker.recoveryWindowNights else { break }
            guard let loaded = load(entry.sessionId), BaselineTracker.isBaselineCandidate(loaded) else { continue }
            sessions.append(loaded)
            nights.insert(sleepSchedule.nightKey(for: loaded.startDate))
        }
        return sessions
    }
}

/// Where a night's baseline comes from (`ReanalysisService.baselineWindowSource`).
enum BaselineWindowSource {
    /// The tracker's stored nights are the night's whole window.
    case tracker
    /// The window is rebuilt from these archived candidates, newest first.
    case archive([SessionArchiveEntry])
}

/// Archive-rebuilt baselines already computed, so the several reads one
/// re-score makes (window, classification, score) rebuild once. Keyed by the
/// night, the sleep schedule that places the nights, and the index entries
/// the window was built from (ids and file hashes), compared in full: a
/// session archived, changed or deleted since, or a schedule changed since,
/// is a different key and nothing stale is read.
struct ArchivedBaselineMemo {
    struct Value {
        let stats: BaselineTracker.RecoveryBaselineStats?
    }

    struct Key: Hashable {
        struct Candidate: Hashable {
            let sessionId: UUID
            let fileHash: String
        }

        let sessionId: UUID
        let sessionStart: Date
        let bedtimeHour: Int
        let bedtimeMinute: Int
        let sleepHours: Double
        let candidates: [Candidate]

        init(session: HRVSession, candidates: [SessionArchiveEntry], sleepSchedule: SleepSchedule) {
            sessionId = session.id
            sessionStart = session.startDate
            (bedtimeHour, bedtimeMinute, sleepHours) = (sleepSchedule.bedtimeHour, sleepSchedule.bedtimeMinute, sleepSchedule.sleepHours)
            self.candidates = candidates.map { Candidate(sessionId: $0.sessionId, fileHash: $0.fileHash) }
        }
    }

    private var values: [Key: Value] = [:]

    func value(for key: Key) -> Value? {
        values[key]
    }

    /// Stores `stats`; a memo at `ReanalysisConstants.baselineMemoCapacity`
    /// is emptied first, so it never grows past that.
    mutating func store(_ stats: BaselineTracker.RecoveryBaselineStats?, for key: Key) {
        if values.count >= ReanalysisConstants.baselineMemoCapacity { values.removeAll() }
        values[key] = Value(stats: stats)
    }
}
