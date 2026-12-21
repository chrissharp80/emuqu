import Foundation

/// Loads and removes the sample nights for the screens that offer them: the
/// Dashboard's first-run card and Settings → Troubleshooting.
///
/// `DemoSessionSeeder` makes the nights; this is the part that knows the app.
/// It hands the seeder the real analysis pipeline, scores each night the way a
/// morning is scored, and — the half that matters more — undoes everything a
/// sample night touched when the user is done with them:
///
/// - the archive entries, through the ordinary delete, which tombstones each
///   id so no sync pull can bring it back;
/// - the iCloud copies, through the same `uploadDeletion` every other delete
///   path uses;
/// - the rolling HRV baseline the nights fed, rebuilt from the recordings
///   that remain, and the settings baseline it mirrors, put back to what it
///   was before the first sample night if no recording remains to rebuild it.
///
/// Real sessions are never candidates. Removal selects by the sample tag's
/// fixed id and by the ids this device seeded (`Ledger`); a real recording
/// carries neither.
@MainActor
struct SampleDataLibrary {
    let analysisPipeline: HRVAnalysisPipeline
    let archive: SessionArchive
    let archiveSignal: ArchiveSignal
    let baselineTracker: BaselineTracker
    /// Scores each sample night the way a morning is scored.
    let morning: MorningSessionPipeline
    let scoring: SessionScoringContext
    let settingsManager: SettingsManager
    /// Sends one deletion to iCloud. Production passes
    /// `CloudKitSyncManager.uploadDeletion`, the call every delete path makes.
    let deleteFromCloud: @Sendable (UUID) async -> Void
    var defaults: UserDefaults = .standard

    /// Loading and removal both take seconds; two at once, from the Dashboard
    /// card and the Settings row, would seed everything twice or remove while
    /// seeding.
    private static var isBusy = false

    /// Where the ledger lives in `defaults`.
    static let ledgerKey = "sampleData.ledger.v1"
    /// Where ledger bytes that no longer decode are kept before the ledger
    /// is written over or cleared.
    static let undecodableLedgerKey = "sampleData.ledger.v1.undecodable"

    init(collector: RRCollector, cloudSync: CloudKitSyncManager) {
        self.init(collector: collector) { await cloudSync.uploadDeletion($0) }
    }

    /// Over the collector's archive, baseline, scoring and morning pipeline.
    init(collector: RRCollector, deleteFromCloud: @escaping @Sendable (UUID) async -> Void) {
        analysisPipeline = collector.analysisPipeline
        archive = collector.archive
        archiveSignal = collector.archiveSignal
        baselineTracker = collector.baselineTracker
        morning = collector.morning
        scoring = collector.scoring
        settingsManager = collector.settingsManager
        self.deleteFromCloud = deleteFromCloud
    }

    /// Whether any sample night is in the archive.
    var isPresent: Bool {
        !sampleIds.isEmpty
    }

    private var sampleIds: [UUID] {
        DemoSessionSeeder.sampleSessionIds(in: archive.store.entries, seededIds: Set(loadLedger().sessionIds))
    }

    // MARK: - Load

    /// Seed the sample nights. `progress` reports nights built so far and the total.
    /// Returns the number of nights added.
    @discardableResult
    func load(
        nights: Int = DemoSessionSeeder.defaultNightCount, progress: @MainActor (Int, Int) -> Void
    ) async throws -> Int {
        guard !Self.isBusy else { throw SampleDataError.busy }
        Self.isBusy = true
        defer { Self.isBusy = false }
        recordPriorBaselineIfNeeded()
        do {
            let ids = try await DemoSessionSeeder.seed(
                DemoSessionSeeder.nightPlans(count: nights, now: Date()), into: archive,
                pipeline: pipeline, finalize: finalize, progress: progress
            )
            guard !ids.isEmpty else { throw SampleDataError.noOpenNights }
            appendToLedger(ids)
            archiveSignal.notifyChanged()
            return ids.count
        } catch {
            await undoFailedSeed()
            throw error
        }
    }

    /// A seed that failed after `finalize` ran has already let sample nights
    /// into the baseline, and the tracker may have pushed their values into
    /// the settings baseline. Nothing of the seed is left to remove later, so
    /// rebuild the tracker, put back the settings baseline as `remove()`
    /// does, and drop a ledger that recorded no nights so the next load
    /// records the prior baseline afresh.
    private func undoFailedSeed() async {
        await rebuildBaseline()
        restoreSettingsBaselineIfNeeded()
        guard loadLedger().sessionIds.isEmpty else { return }
        clearLedger()
    }

    /// The app's own analysis: window selection within the estimated sleep,
    /// as a morning with no Apple Watch data runs it. Falls back to the whole
    /// night when no window qualifies, as streaming does.
    ///
    /// Each night gets its own window selector, configured as the collector's
    /// is: the selector remembers the last night's organized-recovery zones,
    /// and nights analysed side by side would otherwise read each other's.
    private var pipeline: DemoSessionSeeder.NightPipeline {
        let shared = analysisPipeline
        let ansConfig = scoring.currentANSConfig
        return DemoSessionSeeder.NightPipeline(analyze: { session in
            let analysis = HRVAnalysisPipeline(
                artifactDetector: shared.artifactDetector, windowSelector: WindowSelector(), healthKit: shared.healthKit
            )
            let windowed = await analysis.analyzeWithAutoWindow(
                session: session, sleepStartMs: session.sleepStartMs, wakeTimeMs: session.sleepEndMs,
                trainingContext: nil, ansConfig: ansConfig
            )
            guard windowed == nil, let series = session.rrSeries else { return windowed }
            let flags = analysis.artifactDetector.detectArtifacts(in: series)
            return analysis.analyzeWithoutWindow(series: series, flags: flags, peakCapacity: nil, trainingContext: nil, ansConfig: ansConfig)
        })
    }

    /// Score one night as acceptance does — quality gate, composite score
    /// against the baseline so far, frozen readiness — then let it into the
    /// baseline so the next night is scored against it.
    private func finalize(_ night: HRVSession) async -> HRVSession {
        var session = night
        session.notes = Self.sampleNote
        guard let result = night.analysisResult else { return session }
        session.hrvDataQuality = SessionAcceptanceService.classifyHRVQuality(
            result: result, sleepData: night.sleepSnapshot,
            baselineStats: scoring.scoringBaselineStats(for: night),
            recordingStart: night.startDate, recordingEnd: night.endDate ?? night.startDate
        ).dataQuality
        if let outcome = await morning.computeRecoveryScore(for: session, from: result) {
            session.recoveryScore = outcome.score
            session.scoreBreakdown = outcome.breakdown
            session.frozenReadiness = ReanalysisService.computeFrozenReadiness(compositeScore: outcome.breakdown.compositeScore)
        }
        baselineTracker.update(with: session, sleepSchedule: settingsManager.settings.sleepSchedule)
        return session
    }

    /// Shown in the session's notes, so a sample night explains itself
    /// wherever it is opened.
    static var sampleNote: String {
        String(localized: "Sample night: synthetic data generated by Emuqu, not a real recording.", bundle: LanguageManager.appBundle)
    }

    // MARK: - Remove

    /// Remove every sample night and what it fed. Returns the number removed.
    @discardableResult
    func remove() async throws -> Int {
        guard !Self.isBusy else { throw SampleDataError.busy }
        Self.isBusy = true
        defer { Self.isBusy = false }
        let ids = sampleIds
        let archive = self.archive
        let removed = await Task.detached(priority: .userInitiated) {
            DemoSessionSeeder.remove(ids, from: archive)
        }.value
        archiveSignal.notifyChanged()
        sendCloudDeletions(removed)
        await rebuildBaseline()
        guard removed.count == ids.count else { throw SampleDataError.incompleteRemoval(remaining: ids.count - removed.count) }
        restoreSettingsBaselineIfNeeded()
        clearLedger()
        return removed.count
    }

    /// The same deletion every other delete path sends. A no-op when iCloud
    /// sync is off; a tombstone record when the night was never uploaded.
    private func sendCloudDeletions(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let deleteOne = deleteFromCloud
        Task {
            for id in ids {
                await deleteOne(id)
            }
        }
    }

    // MARK: - Baseline

    /// Rebuild the rolling baseline from what is left in the archive.
    ///
    /// Recomputed rather than subtracted: the tracker keeps one point per day
    /// with replacement rules, so "remove the sample nights' points" has no
    /// exact inverse. The archive is the source the tracker is always rebuilt
    /// from after a reinstall; the same rebuild here gives the same answer a
    /// device that never saw the sample nights would have.
    private func rebuildBaseline() async {
        let archive = self.archive
        let entries = archive.store.entries
        let sessions = await Task.detached(priority: .userInitiated) {
            entries.compactMap { archive.retrieveLightweightOrLog($0.sessionId, caller: "sampleDataBaseline") }
        }.value
        baselineTracker.reset()
        baselineTracker.rebuildFromSessions(sessions, sleepSchedule: settingsManager.settings.sleepSchedule)
    }

    /// Records the settings baseline before the first sample night. Not when
    /// the ledger could not be read: sample nights may already have moved the
    /// settings baseline, so the prior one stays unknown.
    private func recordPriorBaselineIfNeeded() {
        var ledger = loadLedger()
        guard !ledger.hasPriorBaseline, !ledger.priorBaselineUnknown else { return }
        let settings = settingsManager.settings
        ledger.priorBaselineRMSSD = settings.baselineRMSSD
        ledger.priorBaselineHR = settings.baselineHR
        ledger.hasPriorBaseline = true
        saveLedger(ledger)
    }

    /// With three or more real nights left the rebuild has already written a
    /// fresh baseline into settings; with fewer it writes nothing, and the
    /// sample nights' value would otherwise stay behind.
    private func restoreSettingsBaselineIfNeeded() {
        let ledger = loadLedger()
        guard !ledger.priorBaselineUnknown else {
            debugLog("[SampleData] Prior settings baseline unknown (ledger was unreadable) — not restored", level: .warning)
            return
        }
        guard ledger.hasPriorBaseline, !baselineTracker.hasValidBaseline else { return }
        var settings = settingsManager.settings
        settings.baselineRMSSD = ledger.priorBaselineRMSSD
        settings.baselineHR = ledger.priorBaselineHR
        settingsManager.settings = settings
    }

    // MARK: - Ledger

    /// What this device seeded, and the settings baseline from before it did.
    struct Ledger: Codable, Equatable {
        var sessionIds: [UUID] = []
        var priorBaselineRMSSD: Double?
        var priorBaselineHR: Double?
        var hasPriorBaseline = false
        /// The ledger this one replaced could not be read, so the settings
        /// baseline from before the first sample night is unknown.
        var priorBaselineUnknown = false
    }

    /// What the stored ledger bytes hold.
    enum LedgerRead {
        case absent
        case loaded(Ledger)
        case undecodable(Data, Error)
    }

    func readLedger() -> LedgerRead {
        guard let data = defaults.data(forKey: Self.ledgerKey) else { return .absent }
        do {
            return .loaded(try JSONDecoder().decode(Ledger.self, from: data))
        } catch {
            return .undecodable(data, error)
        }
    }

    /// The ledger to work from: an empty one when none is stored, and for
    /// bytes that do not decode an empty one whose prior baseline is unknown.
    /// Removal still finds the sample nights by their tag.
    func loadLedger() -> Ledger {
        switch readLedger() {
        case .absent:
            return Ledger()
        case let .loaded(ledger):
            return ledger
        case let .undecodable(_, error):
            debugLog("[SampleData] Ledger unreadable; seeded ids and prior baseline unknown: \(error.localizedDescription)", level: .warning)
            return Ledger(priorBaselineUnknown: true)
        }
    }

    private func saveLedger(_ ledger: Ledger) {
        setAsideUndecodableLedger()
        do {
            defaults.set(try JSONEncoder().encode(ledger), forKey: Self.ledgerKey)
        } catch {
            debugLog("[SampleData] Ledger not saved: \(error.localizedDescription)", level: .warning)
        }
    }

    private func clearLedger() {
        setAsideUndecodableLedger()
        defaults.removeObject(forKey: Self.ledgerKey)
    }

    /// Keeps ledger bytes that do not decode under `undecodableLedgerKey`
    /// before anything writes over or clears them.
    private func setAsideUndecodableLedger() {
        guard case let .undecodable(data, error) = readLedger() else { return }
        defaults.set(data, forKey: Self.undecodableLedgerKey)
        debugLog("[SampleData] Unreadable ledger kept under \(Self.undecodableLedgerKey): \(error.localizedDescription)", level: .warning)
    }

    private func appendToLedger(_ ids: [UUID]) {
        var ledger = loadLedger()
        ledger.sessionIds += ids
        saveLedger(ledger)
    }
}

extension SampleDataLibrary.Ledger {
    /// Every field may be missing, so a ledger written with fewer fields
    /// still decodes, each absent field at its default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionIds = try container.decodeIfPresent([UUID].self, forKey: .sessionIds) ?? []
        priorBaselineRMSSD = try container.decodeIfPresent(Double.self, forKey: .priorBaselineRMSSD)
        priorBaselineHR = try container.decodeIfPresent(Double.self, forKey: .priorBaselineHR)
        hasPriorBaseline = try container.decodeIfPresent(Bool.self, forKey: .hasPriorBaseline) ?? false
        priorBaselineUnknown = try container.decodeIfPresent(Bool.self, forKey: .priorBaselineUnknown) ?? false
    }
}

/// Why loading or removing sample data did not complete.
enum SampleDataError: LocalizedError, Equatable {
    case busy
    case noOpenNights
    case incompleteRemoval(remaining: Int)

    var errorDescription: String? {
        switch self {
        case .busy:
            String(localized: "Sample data is already being updated. Try again in a moment.", bundle: LanguageManager.appBundle)
        case .noOpenNights:
            String(localized: "Every recent night already has a recording, so no sample nights were added.", bundle: LanguageManager.appBundle)
        case let .incompleteRemoval(remaining):
            String(localized: "\(remaining) sample nights could not be removed. Try again.", bundle: LanguageManager.appBundle)
        }
    }
}
