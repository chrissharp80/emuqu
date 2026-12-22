import Foundation
import UIKit

/// Personal baseline tracking for multi-night HRV trends
/// Per design spec v8.1: one reading per night, with the 7 most recent
/// nights for display and up to 60 for the recovery score's baseline.
///
/// # Concurrency contract
///
/// **All current callers are `@MainActor`-isolated** (RRCollector and its
/// extensions, the dashboard). The class is NOT marked `@MainActor`
/// so it can be future-proofed for background callers (e.g. session
/// rebuild from a detached migration task). The `NSRecursiveLock` below
/// is what protects mutable state for that future-cross-thread scenario
/// — every public accessor that reads or writes `currentBaseline` /
/// `historicalData` MUST acquire `lock` first.
///
/// **`@unchecked Sendable`** acknowledges the lock-protected design.
/// Without it, Swift 6 strict-concurrency would refuse to pass a
/// BaselineTracker instance across actor boundaries. The "unchecked"
/// label is honest: the compiler isn't verifying the lock discipline;
/// the maintainer is.
///
/// If you add a new mutating method, follow the pattern of `update(with:)`
/// — acquire `lock`, mutate, release. If you add a new reader, follow
/// `baseline` — `lock.lock(); defer { lock.unlock() }`.
/// Do NOT release the lock and then re-touch the protected state.
///
/// The stored state and the recovery-score statistics live here; admission,
/// the display baseline and the file are in BaselineTracker+Admission,
/// +DisplayBaseline and +Persistence.
final class BaselineTracker: @unchecked Sendable {
    // MARK: - Types

    /// Personal baseline snapshot
    struct Baseline: Codable {
        let date: Date
        let rmssd: Double
        let sdnn: Double
        let meanHR: Double
        let hf: Double?
        let lf: Double?
        let lfHfRatio: Double?
        let dfaAlpha1: Double?
        let stressIndex: Double?
        let readinessScore: Double?
        let sampleCount: Int

        /// Minimum samples required for valid baseline
        static let minimumSamples = 3
    }

    /// Deviation from baseline for a single session
    struct BaselineDeviation: Codable {
        let rmssdDeviation: Double? // Percentage deviation
        let sdnnDeviation: Double?
        let meanHRDeviation: Double?
        let hfDeviation: Double?
        let lfHfDeviation: Double?
        let stressDeviation: Double?
        let readinessDeviation: Double?
    }

    /// Statistics for z-score based recovery scoring (Plews et al., Buchheit 2014)
    /// Uses ln(RMSSD) for normalization as per evidence base
    struct RecoveryBaselineStats {
        /// Mean of ln(RMSSD) over the rolling window (up to the last 60 stored
        /// nights — a count of nights, not a 60-day date window)
        let lnRmssdMean: Double
        /// Standard deviation of ln(RMSSD) over the rolling window
        let lnRmssdSD: Double
        /// Coefficient of variation of 7-day ln(RMSSD) (reduced CV signals overreaching)
        let lnRmssdCV7Day: Double?
        /// Mean resting HR over the rolling window (for RHR z-score adjustment)
        let meanHRBaseline: Double
        /// SD of resting HR over the rolling window
        let meanHRSD: Double
        /// Number of days in the rolling window
        let daysInWindow: Int
        /// Date of the most recent data point in the baseline window.
        /// Used to detect stale baselines (no sessions for 7+ days).
        var lastDataPointDate: Date?

        /// Minimum number of days required for valid z-score computation.
        /// Aligned with the trend analysis baseline (which also needs 3 sessions)
        /// so users see consistent baseline status across the app.
        /// Z-scores are less precise with few data points but improve as data accumulates.
        static let minimumDays = 3
    }

    /// Callback invoked when baseline changes — wired by the boundary layer
    /// to sync back to SettingsManager (or whatever display layer needs it).
    typealias BaselineUpdater = (_ rmssd: Double, _ hr: Double) -> Void

    // MARK: - Storage

    let baselineFile: URL
    /// Seals `baselineFile` and opens it: the app's key for the app, a seal
    /// a test controls otherwise.
    let seal: JSONFileSeal
    var currentBaseline: Baseline?
    var historicalData: [BaselineDataPoint] = []
    let fileManager = FileManager.default
    let lock = NSRecursiveLock()
    let onBaselineUpdated: BaselineUpdater?
    /// Why `save()` must not write over `baselineFile` yet, or nil when it may.
    /// Set by `load()`; read and cleared under `lock`.
    var saveHold: SaveHold?

    /// Why the file at `baselineFile` must not be written over.
    enum SaveHold {
        /// The file could not be read but may be intact: iOS file protection
        /// kept it unreadable (a background launch before the first unlock),
        /// or the read failed for a reason that can pass (out of file
        /// descriptors, an I/O error; `FileReadFailure.transient`). It is read
        /// again when protected data is available, the app becomes active or
        /// goes to the background, or before the next change, and the nights
        /// taken in meanwhile are merged onto it (`reloadAfterUnlock()`).
        case fileNotRead
        /// The file did not decode and the copy of its bytes could not be
        /// written aside, so the file is the only copy of what it held. Each
        /// save writes the copy again from `undecodableBytes`.
        case unreadableNotSetAside
    }

    /// The bytes of a file that did not decode, kept while their copy aside
    /// has not been written (`.unreadableNotSetAside`). Under `lock`.
    var undecodableBytes: Data?

    /// Set when a save could not seal the nights (no key reachable), so the
    /// file still holds the previous save; the unlock observers save again.
    /// Under `lock`.
    var unsavedChanges = false

    /// Whether the unlock observers are installed. Under `lock`, or in `init`.
    var observingUnlock = false

    /// The sleep schedule of the last `update` or `rebuildFromSessions`, which
    /// merging the nights held in memory onto a file read after unlock needs.
    /// Under `lock`.
    var lastSleepSchedule: SleepSchedule?

    /// Protected-data, become-active and background observers, installed
    /// when the file could not be read at load or a save could not be sealed.
    let unlockObservers = NotificationTokens()

    /// Set under `lock` when a change was committed; `notifyIfChanged()`
    /// runs the callback for it once the lock is released, so the callback
    /// (which syncs the settings) never runs while this tracker's lock is
    /// held and cannot deadlock against a thread waiting for it.
    var changedSinceNotify = false

    /// Data point for baseline calculation. Internal rather than `private`
    /// so `BaselineTracker+NightReplacement.swift` can name it.
    struct BaselineDataPoint: Codable {
        /// Session start. The night slot is derived from it.
        let date: Date
        /// Session end, for the morning-reading rule. Nil on points saved
        /// before it was recorded; those fall back to `date`.
        let endDate: Date?
        /// The session the reading came from, so a re-analysis of that
        /// session replaces or removes it (`isReading(_:of:)`). Nil on points
        /// saved before it was recorded; those are matched by `date`.
        let sessionId: UUID?
        let rmssd: Double
        let sdnn: Double
        let meanHR: Double
        let hf: Double?
        let lf: Double?
        let lfHfRatio: Double?
        let dfaAlpha1: Double?
        let stressIndex: Double?
        let readinessScore: Double?

        // Window quality metrics (for replacement decisions)
        let isConsolidated: Bool?
        let isOrganizedRecovery: Bool?
        let windowHRStability: Double?
        let artifactPercentage: Double?
    }

    struct StoredData: Codable {
        var baseline: Baseline?
        var historicalData: [BaselineDataPoint]
    }

    // MARK: - Configuration

    /// Rolling window of the display baseline and the 7-day CV: the 7 most
    /// recent stored nights (a count of nights, not a date window, so a gap
    /// in recording does not empty it).
    /// 7-day rolling ln(RMSSD) baseline; collapsing CV = non-functional
    /// overreaching — Plews, Laursen, Buchheit et al., Sports Med 2013;43:773-781;
    /// Eur J Appl Physiol 2012;112:3729.
    static let baselineWindowDays = 7

    /// Maximum historical points to store (limit storage growth)
    static let maxHistoricalPoints = 90

    /// Nights the recovery score's baseline reads: the most recent 60 stored
    /// nights (`stats(from:)`, `baselineRMSSDs(rebuiltFrom:beforeNightOf:sleepSchedule:)`).
    static let recoveryWindowNights = 60

    // MARK: - Initialization

    /// The app's tracker, on `HRVBaseline.json` in the App Group container
    /// (Documents when the group is unavailable).
    /// - Parameter onBaselineUpdated: Callback invoked with (rmssd, hr) whenever the
    ///   baseline changes. The caller wires this to SettingsManager or any display layer.
    ///   Passing nil disables sync (useful in tests).
    convenience init(onBaselineUpdated: BaselineUpdater? = nil) {
        let container = AppConfig.sharedContainerURL()
        debugLog("[Baseline] Using container: \(container.path)")
        self.init(baselineFile: container.appendingPathComponent("HRVBaseline.json"), onBaselineUpdated: onBaselineUpdated)
    }

    /// A tracker persisted at `baselineFile`, sealed with the app's key.
    /// Tests pass a temporary file so they never read or overwrite the app's
    /// own baseline.
    convenience init(baselineFile: URL, onBaselineUpdated: BaselineUpdater? = nil) {
        self.init(baselineFile: baselineFile, seal: .app, onBaselineUpdated: onBaselineUpdated)
    }

    /// A tracker persisted at `baselineFile` and sealed with `seal`.
    ///
    /// The stored display baseline is recomputed from the stored nights on
    /// load rather than trusted as saved, so it always follows the current
    /// window rule before it is pushed to the callback.
    init(baselineFile: URL, seal: JSONFileSeal, onBaselineUpdated: BaselineUpdater?) {
        self.onBaselineUpdated = onBaselineUpdated
        self.baselineFile = baselineFile
        self.seal = seal
        load()
        if saveHold == .fileNotRead { observeUnlock() }
        recalculateBaseline()
        // Sync loaded baseline on startup
        notify(currentBaseline)
        debugLog("[Baseline] Loaded \(historicalData.count) data points, baseline: \(currentBaseline != nil ? "available" : "not yet established")")
    }

    // MARK: - Public API

    /// Get current baseline
    var baseline: Baseline? {
        lock.lock()
        defer { lock.unlock() }
        return currentBaseline
    }

    /// Check if baseline is established (minimum samples collected)
    var hasValidBaseline: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let baseline = currentBaseline else { return false }
        return baseline.sampleCount >= Baseline.minimumSamples
    }

    /// Days of data collected
    var daysCollected: Int {
        lock.lock()
        defer { lock.unlock() }
        return historicalData.count
    }

    /// Compute recovery baseline stats for z-score scoring
    /// Uses ln(RMSSD) from up to the last 60 stored nights (by count, not a
    /// date window) per Plews/Buchheit methodology.
    /// Every stored night is included, so this is the baseline to SHOW. To
    /// SCORE a night, use `recoveryBaselineStats(excludingNightOf:sleepSchedule:)`,
    /// which reads only the nights before it.
    var recoveryBaselineStats: RecoveryBaselineStats? {
        lock.lock()
        defer { lock.unlock() }
        return Self.stats(from: historicalData)
    }

    /// Baseline stats to score `session` against: the stored nights BEFORE
    /// the one the session belongs to. Once a night is accepted its reading
    /// sits in the baseline, and scoring it against itself pulls the z-score
    /// toward zero. The cited method compares a day's value with a reference
    /// built from earlier days only (Kiviniemi 2007: "ten earlier
    /// measurements"; Plews 2013 / Buchheit 2014: SWC from the preceding
    /// baseline), so re-scoring an old night must not read the nights after
    /// it either. On the live morning path there are no later nights, so this
    /// is every stored night except tonight.
    func recoveryBaselineStats(
        excludingNightOf session: HRVSession,
        sleepSchedule: SleepSchedule
    ) -> RecoveryBaselineStats? {
        lock.lock()
        defer { lock.unlock() }
        return Self.stats(from: historicalData.filter { sleepSchedule.isNight(of: $0.date, beforeNightOf: session.startDate) })
    }

    /// The 60 most recent points, or nil below `minimumDays`.
    static func stats(from points: [BaselineDataPoint]) -> RecoveryBaselineStats? {
        guard points.count >= RecoveryBaselineStats.minimumDays else { return nil }
        let recentData = Array(points.suffix(Self.recoveryWindowNights))
        let lnValues = lnRmssdValues(recentData)
        guard lnValues.count >= RecoveryBaselineStats.minimumDays else { return nil }
        return baselineStats(recentData: recentData, lnValues: lnValues)
    }

    /// ln(RMSSD) values — zero/negative RMSSD is invalid and dropped.
    private static func lnRmssdValues(_ points: [BaselineDataPoint]) -> [Double] {
        points.compactMap { point -> Double? in
            guard point.rmssd > 0 else { return nil }
            return log(point.rmssd)
        }
    }

    private static func baselineStats(
        recentData: [BaselineDataPoint],
        lnValues: [Double]
    ) -> RecoveryBaselineStats {
        let lnMean = lnValues.mean
        let hrValues = recentData.map(\.meanHR)
        return RecoveryBaselineStats(
            lnRmssdMean: lnMean,
            lnRmssdSD: max(Self.widenedLnSD(lnValues), BaselineConstants.lnRmssdSDFloor), // Floor SD to prevent division by zero
            lnRmssdCV7Day: sevenDayCV(recentData),
            meanHRBaseline: hrValues.mean,
            // Widened like the ln(RMSSD) SD: three similar nights give a
            // sample SD near the floor, and a 2 bpm rise would read as a
            // several-SD elevation in both the Tier-1 resting-HR adjustment
            // and the vitals sleep-HR sub-score.
            meanHRSD: max(hrValues.sampleSD * Self.smallSampleWidening(count: hrValues.count), BaselineConstants.meanHRSDFloor),
            daysInWindow: lnValues.count,
            lastDataPointDate: recentData.last?.date
        )
    }

    /// Sample variance (N-1) is appropriate here: we're estimating an
    /// individual's true day-to-day variability from a finite sample of 3–60
    /// nightly values. With fewer data points the estimate is noisier but improves
    /// as data accumulates.
    ///
    /// Small-sample confidence widening. z-scores
    /// become valid at `minimumDays` = 3, but with only 3–4 similar nights the
    /// sample SD can collapse toward the 0.10 floor (`lnRmssdSDFloor`), and dividing a real
    /// ln(RMSSD) deviation by a near-zero SD yields a huge |z| → bang-bang 0/100
    /// scores that swing wildly night to night before the baseline has
    /// stabilised. Rather than raise `minimumDays` toward 7 (which would
    /// withhold ANY score for the first week and regress the cold-start
    /// experience), we keep the score available but WIDEN the effective SD when
    /// the window is short — inflating the denominator shrinks |z| toward 0,
    /// pulling early scores toward the neutral middle until enough nights
    /// accumulate to trust the spread. The factor is 1.0 once the window reaches
    /// the 7-day baseline length and grows as the count drops below it (≈1.53× at
    /// 3 days), decaying smoothly. This is the standard "shrink toward the prior
    /// under low confidence" treatment and is cheaper and less disruptive than
    /// gating the score.
    /// `static` and `internal` so `DailyLoopAnalysis` can use the SAME
    /// estimator rather than its own un-widened SD. With three nights of
    /// data the two differ by a factor of 1.53, which is enough to push a
    /// morning the score treats as z = -0.33 — inside the Smallest
    /// Worthwhile Change band — across the daily-loop analysis's -0.5 boundary
    /// and print "below baseline" next to a score that says otherwise.
    static func widenedLnSD(_ lnValues: [Double]) -> Double {
        lnValues.sampleSD * smallSampleWidening(count: lnValues.count)
    }

    /// The factor a baseline SD over `count` nights is widened by: 1 from the
    /// 7-night baseline length up, √(7/n) below it (≈1.53 at 3 nights). The
    /// ln(RMSSD) SD (`widenedLnSD`) and the resting-HR SD both use it, so the
    /// two z-scores shrink toward 0 alike while the baseline is short.
    static func smallSampleWidening(count: Int) -> Double {
        let confidenceFloor = Self.baselineWindowDays // 7
        return count >= confidenceFloor ? 1.0 : sqrt(Double(confidenceFloor) / Double(count))
    }

    /// 7-day CV of ln(RMSSD) — Plews: reduced CV signals overreaching. The
    /// window is the 7 most recent stored nights, as for the display
    /// baseline (`baselineWindowDays`).
    private static func sevenDayCV(_ points: [BaselineDataPoint]) -> Double? {
        guard points.count >= 7 else { return nil }
        let ln7 = lnRmssdValues(Array(points.suffix(7)))
        guard ln7.count >= 3 else { return nil }
        return Statistics.coefficientOfVariation(ln7).map { $0 * 100.0 }
    }

    /// Whether a reading of the session `id` is among the stored nights.
    func holdsReading(of id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return historicalData.contains { $0.sessionId == id }
    }

    /// The RMSSD the stored night of the session `id` holds, or nil when the
    /// baseline holds no reading of it.
    func heldRMSSD(of id: UUID) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return historicalData.first { $0.sessionId == id }?.rmssd
    }

    /// Reset baseline (start fresh): forgets every stored night and saves the
    /// empty baseline. A file that could not be read at load is written over
    /// without being read first, as its nights are the ones being discarded; a file
    /// that did not decode and whose copy could not be written aside stays
    /// protected (`mayWriteFile()`).
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        currentBaseline = nil
        historicalData = []
        if saveHold == .fileNotRead { saveHold = nil }
        save()
    }

    deinit { unlockObservers.removeAll() }
}

// MARK: - Replacing rebuild

extension BaselineTracker {
    /// The start of a replacing rebuild: forgets every stored night except
    /// the readings of `unreadable`, archived sessions the rebuild could not
    /// read this time, and saves the result. With none, a plain `reset()`.
    func reset(keepingReadingsOf unreadable: Set<UUID>) {
        guard !unreadable.isEmpty else { return reset() }
        debugLog("[Baseline] rebuild keeps the stored readings of \(unreadable.count) sessions it could not read", level: .warning)
        defer { notifyIfChanged() }
        lock.lock()
        defer { lock.unlock() }
        historicalData = historicalData.filter { point in point.sessionId.map(unreadable.contains) ?? false }
        if saveHold == .fileNotRead { saveHold = nil }
        commitChanges()
    }
}

// MARK: - Nights not stored yet

extension BaselineTracker {
    /// The stored nights with sessions not stored yet merged in, by the rules
    /// `update(with:sleepSchedule:)` applies, held apart from the tracker:
    /// nothing in it is stored. A batch import scores each night against the
    /// nights before it, the earlier nights of the batch included, before any
    /// of them is written (`SessionImport`).
    struct PendingNights {
        fileprivate(set) var points: [BaselineDataPoint]
    }

    /// The stored nights, to merge sessions not stored yet into.
    func pendingNights() -> PendingNights {
        lock.lock()
        defer { lock.unlock() }
        return PendingNights(points: historicalData)
    }

    /// Merges `session` into `nights` as `update(with:sleepSchedule:)` merges
    /// it into the stored nights: a reading of it already there goes, and it
    /// joins its night's slot when it passes the baseline gates.
    func admit(_ session: HRVSession, to nights: inout PendingNights, sleepSchedule: SleepSchedule) {
        nights.points.removeAll { Self.isReading($0, of: session) }
        guard let result = session.analysisResult, admitsToBaseline(session, result: result) else { return }
        Self.mergeIntoNight(Self.dataPoint(session: session, result: result), into: &nights.points, sleepSchedule: sleepSchedule)
    }

    /// `recoveryBaselineStats(excludingNightOf:sleepSchedule:)` over `nights`
    /// instead of the stored nights.
    func recoveryBaselineStats(
        excludingNightOf session: HRVSession, sleepSchedule: SleepSchedule, in nights: PendingNights
    ) -> RecoveryBaselineStats? {
        return Self.stats(
            from: nights.points.filter { sleepSchedule.isNight(of: $0.date, beforeNightOf: session.startDate) }.sorted { $0.date < $1.date }
        )
    }
}
