@testable import Emuqu
import XCTest

/// Saving imported RR recordings (`SessionImport`): every night is scored on
/// save against the nights before it, and a batch that fails partway still
/// hands what it wrote to the baseline.
@MainActor
final class SessionImportScoringTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SessionImportScoring-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true))
    private let ownedSettings = TestOwned<SettingsManager>()
    private var settings: SettingsManager {
        ownedSettings {
            SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        }
    }
    private lazy var tracker = BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))
    private let ownedArchiveSignal = TestOwned<ArchiveSignal>()
    private let ownedCloudSync = TestOwned<CloudKitSyncManager>()
    private let ownedSessionState = TestOwned<SessionState>()
    private var sessionImport: SessionImport {
        SessionImport(
            archive: archive, archiveSignal: ownedArchiveSignal { ArchiveSignal() }, baselineTracker: tracker,
            cloudSyncManager: ownedCloudSync {
                CloudKitSyncManager.isolated(
                    archive: archive, directory: directory.appendingPathComponent("Sync", isDirectory: true), settings: settings
                )
            },
            sessionState: ownedSessionState { SessionState() }, settingsManager: settings
        )
    }

    override func setUp() async throws {
        try await super.setUp()
        try requireEncryptionKey()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defer { ownedSettings.release() }
        defer { ownedSessionState.release() }
        defer { ownedCloudSync.release() }
        defer { ownedArchiveSignal.release() }
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try await super.tearDown()
    }

    /// A night recorded at 23:00 `daysAgo` days ago, with beats, analysed
    /// whole as an import is, and unscored as the import screens leave it.
    private func importedNight(daysAgo: Int, rmssd: Double) -> HRVSession {
        let midnight = Calendar.current.startOfDay(for: Date())
        let start = midnight.addingTimeInterval(Double(-daysAgo) * 86_400 + 23 * 3_600)
        let id = UUID()
        let timeDomain = TimeDomainMetrics(
            meanRR: 1_000, sdnn: 55, rmssd: rmssd, pnn50: 20, sdsd: rmssd * 0.9, meanHR: 60, sdHR: 5, triangularIndex: nil
        )
        let nonlinear = NonlinearMetrics(
            sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95
        )
        let result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 500, timeDomain: timeDomain, frequencyDomain: nil, nonlinear: nonlinear,
            ansMetrics: nil, artifactPercentage: 2, cleanBeatCount: 500, analysisDate: start
        )
        return HRVSession(
            id: id, startDate: start, endDate: start.addingTimeInterval(8 * 3_600), state: .complete,
            sessionType: .overnight, rrSeries: RRSeries(points: createRealisticPoints(count: 600, meanRR: 1_000), sessionId: id, startDate: start),
            analysisResult: result, artifactFlags: nil, recoveryScore: nil, tags: [], notes: nil,
            importedMetrics: nil, deviceProvenance: nil, sleepStartMs: nil, sleepEndMs: nil
        )
    }

    /// Three stored nights the scores are measured against.
    private func storedNights() -> [HRVSession] {
        [(10, 50.0), (9, 52.0), (8, 48.0)].map { importedNight(daysAgo: $0.0, rmssd: $0.1) }
    }

    /// The expected score of each of `nights`, oldest first, from a tracker
    /// of its own fed the stored nights and then each scored night in turn.
    private func expectedScores(of nights: [HRVSession], after stored: [HRVSession]) -> [Double?] {
        let reference = BaselineTracker(baselineFile: directory.appendingPathComponent("Reference-\(UUID().uuidString).json"))
        let schedule = settings.settings.sleepSchedule
        reference.rebuildFromSessions(stored, sleepSchedule: schedule)
        return nights.map { night in
            let context = RescoreContext(
                baselineStats: reference.recoveryBaselineStats(excludingNightOf: night, sleepSchedule: schedule),
                typicalSleepHours: settings.settings.typicalSleepHours,
                scoringConfig: RecoveryScoreCalculator.ScoringConfiguration(from: settings.settings)
            )
            let scored = SessionImport.scored(night, context: context)
            reference.update(with: scored, sleepSchedule: schedule)
            return scored.recoveryScore
        }
    }

    /// A batch of three overnights stores three scores, each against the
    /// stored nights and the batch's earlier nights: the last one's baseline
    /// holds five nights, not the three stored before the import.
    func testABatchImportScoresEachNightAgainstTheNightsBeforeIt() async throws {
        let stored = storedNights()
        tracker.rebuildFromSessions(stored, sleepSchedule: settings.settings.sleepSchedule)
        let nights = [importedNight(daysAgo: 1, rmssd: 38), importedNight(daysAgo: 3, rmssd: 30), importedNight(daysAgo: 2, rmssd: 35)]

        let saved = try await sessionImport.saveBatch(nights)

        XCTAssertEqual(saved, 3)
        let oldestFirst = nights.sorted { $0.startDate < $1.startDate }
        let scores = try oldestFirst.map { try XCTUnwrap(archive.retrieve($0.id)).recoveryScore }
        XCTAssertTrue(scores.allSatisfy { $0 != nil }, "every imported night is scored")
        let expected = expectedScores(of: oldestFirst, after: stored)
        for (score, want) in zip(scores, expected) {
            XCTAssertEqual(try XCTUnwrap(score), try XCTUnwrap(want), accuracy: 1e-9)
        }
        let last = try XCTUnwrap(archive.retrieve(oldestFirst[2].id))
        XCTAssertEqual(last.scoreBreakdown?.scoringVersion, ScoringVersion.current)
        let storedOnly = expectedScores(of: [oldestFirst[2]], after: stored)[0]
        XCTAssertNotEqual(last.recoveryScore, storedOnly, "the earlier imported nights are in its baseline")
    }

    /// A night imported from before every stored night: the baseline holds
    /// only later nights, the archive holds ten earlier ones. It is scored
    /// against those ten, rebuilt from the archive, not on the absolute bands.
    func testAnImportOlderThanTheStoredNightsIsScoredAgainstTheArchivedNightsBeforeIt() async throws {
        let schedule = settings.settings.sleepSchedule
        let earlier = (111 ... 120).map { importedNight(daysAgo: $0, rmssd: 60) }
        for night in earlier { try archive.archive(night) }
        tracker.rebuildFromSessions((1 ... 5).map { importedNight(daysAgo: $0, rmssd: 55) }, sleepSchedule: schedule)
        let night = importedNight(daysAgo: 100, rmssd: 40)
        let rebuilt = try XCTUnwrap(BaselineTracker.recoveryBaselineStats(rebuiltFrom: earlier, beforeNightOf: night, sleepSchedule: schedule))

        try await sessionImport.save(night)

        let score = try XCTUnwrap(archive.retrieve(night.id)?.recoveryScore)
        XCTAssertEqual(score, try XCTUnwrap(scoreOf(night, against: rebuilt)), accuracy: 1e-9)
        XCTAssertNotEqual(score, scoreOf(night, against: nil), "scored with no baseline")
    }

    private func scoreOf(_ night: HRVSession, against baseline: BaselineTracker.RecoveryBaselineStats?) -> Double? {
        let context = RescoreContext(
            baselineStats: baseline, typicalSleepHours: settings.settings.typicalSleepHours,
            scoringConfig: RecoveryScoreCalculator.ScoringConfiguration(from: settings.settings)
        )
        return SessionImport.scored(night, context: context).recoveryScore
    }

    /// A single import is scored when it is saved.
    func testASingleImportIsScored() async throws {
        let stored = storedNights()
        tracker.rebuildFromSessions(stored, sleepSchedule: settings.settings.sleepSchedule)
        let night = importedNight(daysAgo: 1, rmssd: 40)

        try await sessionImport.save(night)

        let score = try XCTUnwrap(archive.retrieve(night.id)?.recoveryScore)
        XCTAssertEqual(score, try XCTUnwrap(expectedScores(of: [night], after: stored)[0]), accuracy: 1e-9)
    }

    /// A batch that fails partway (here: a later night merges into a stored
    /// night whose file is gone) still puts the night it wrote into the
    /// baseline, and the error still reaches the caller.
    func testABatchThatFailsPartwayStillFeedsTheBaselineWhatItWrote() async throws {
        let broken = importedNight(daysAgo: 5, rmssd: 50)
        _ = try archive.archive(broken)
        try FileManager.default.removeItem(at: archive.archiveDirectory.appendingPathComponent("\(broken.id.uuidString).json"))
        let written = importedNight(daysAgo: 6, rmssd: 50)
        let copy = importedNight(daysAgo: 5, rmssd: 52)

        do {
            _ = try await sessionImport.saveBatch([copy, written])
            XCTFail("the failed merge must be reported")
        } catch {}

        XCTAssertTrue(archive.store.exists(written.id), "the earlier night was written")
        XCTAssertTrue(tracker.holdsReading(of: written.id), "and reached the baseline")
    }
}

// MARK: - What an imported recording is

extension SessionImportScoringTests {
    /// A file of `count` one-second beats, which states no date or type.
    private func rrFile(beats count: Int) -> RRDataImporter.ImportResult {
        RRDataImporter.ImportResult(
            rrIntervals: Array(repeating: 1_000, count: count), sourceFormat: .csv,
            originalFileName: "reading.csv", recordingDate: nil, metadata: [:]
        )
    }

    /// A 5-minute RR file imported half an hour after a stored night ends is
    /// a quick reading archived on its own: the night keeps its beats, its
    /// end and its score.
    func testAFiveMinuteImportBesideAStoredNightIsItsOwnQuickReading() async throws {
        let night = importedNight(daysAgo: 2, rmssd: 50)
        _ = try archive.archive(night)
        let before = try XCTUnwrap(archive.retrieve(night.id))
        let nightEnd = try XCTUnwrap(night.endDate)
        var reading = RRDataImporter().createSession(from: rrFile(beats: 300), startingAt: nightEnd.addingTimeInterval(1_800))
        XCTAssertEqual(reading.sessionType, .quick)
        reading.analysisResult = night.analysisResult
        reading.state = .complete

        try await sessionImport.save(reading)

        let entry = try XCTUnwrap(archive.store.entries.first { $0.sessionId == reading.id }, "archived under its own id")
        XCTAssertEqual(entry.sessionType, .quick)
        let after = try XCTUnwrap(archive.retrieve(night.id))
        XCTAssertEqual(after.rrSeries?.points, before.rrSeries?.points)
        XCTAssertEqual(after.endDate, before.endDate)
        XCTAssertEqual(after.recoveryScore, before.recoveryScore)
    }

    /// An eight-hour RR file is an overnight.
    func testAFullNightImportIsAnOvernight() {
        let session = RRDataImporter().createSession(from: rrFile(beats: 8 * 3_600), startingAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(session.sessionType, .overnight)
    }

    /// An Emuqu export from before the `session_type` column states no type:
    /// a 5-minute recording in it is a quick reading, an eight-hour one a night.
    func testAnUntypedEmuquExportIsTypedByItsLength() {
        func recording(beats count: Int) -> RRDataImporter.FlowHRVMultiSessionResult.SessionRRData {
            RRDataImporter.FlowHRVMultiSessionResult.SessionRRData(
                sessionDate: "2026-11-01_0700", date: Date(timeIntervalSince1970: 1_700_000_000),
                rrIntervals: Array(repeating: 1_000, count: count),
                timestamps: (0 ..< count).map { Int64($0) * 1_000 }, sessionType: nil
            )
        }
        let importer = RRDataImporter()
        XCTAssertEqual(importer.createSessionFromFlowHRVData(recording(beats: 300), originalFileName: "e.csv").sessionType, .quick)
        XCTAssertEqual(importer.createSessionFromFlowHRVData(recording(beats: 8 * 3_600), originalFileName: "e.csv").sessionType, .overnight)
    }
}
