@testable import Emuqu
import XCTest

/// A live workout's crash backups are written by one writer, in the order
/// the ticks queued them, so a save's discard never runs ahead of an append
/// queued before it and recreates the files. A stream counts as backed up
/// only once its write landed, and a pause write that failed is tried again.
@MainActor
final class WorkoutBackupWriterTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WorkoutBackupWriterTests-\(UUID().uuidString)", isDirectory: true)
    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector {
            RRCollector(
                polarManager: PolarManager(), healthKit: HealthKitManager.forTests(),
                archive: SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true)),
                rawBackup: TestCollectorStores.rawBackup(in: directory),
                baselineTracker: TestCollectorStores.baselineTracker(in: directory),
                settingsManager: AppDependencies.current.app.settingsManager,
                services: CollectorServices(.current)
            )
        }
    }

    /// The outcomes the writer handed back, in order.
    @MainActor
    private final class OutcomeLog {
        var outcomes: [WorkoutBackupWriter.Outcome] = []
    }

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defer { ownedCollector.release() }
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeWriter(trackBackup: WorkoutTrackBackup, log: OutcomeLog, rawBackup: RawRRBackup? = nil) -> WorkoutBackupWriter {
        let targets = WorkoutBackupWriter.Targets(
            rawBackup: rawBackup ?? RawRRBackup(directory: directory.appendingPathComponent("Raw", isDirectory: true)),
            trackBackup: trackBackup,
            cloudSyncManager: CloudKitSyncManager.isolated(archive: collector.archive, directory: directory.appendingPathComponent("Sync", isDirectory: true))
        )
        return WorkoutBackupWriter(targets: targets, onOutcome: { log.outcomes.append($0) })
    }

    private func rows(_ sessionId: UUID) -> WorkoutBackupWriter.TrackRows {
        WorkoutBackupWriter.TrackRows(
            sessionId: sessionId, sport: .run, startDate: Date().addingTimeInterval(-600), fixes: [],
            samples: (0 ..< 5).map { WorkoutSample(offsetSec: $0) }, healthKitHROffsets: [], baro: [],
            sensorFixes: [], sensorBarometer: []
        )
    }

    private func pauses() -> [PauseTimeline.Event] {
        [PauseTimeline.Event(atElapsed: 120, pausedAt: Date().addingTimeInterval(-300), resumedAt: nil)]
    }

    func testJobsRunInTheOrderQueued() async {
        let trackBackup = WorkoutTrackBackup(directory: directory.appendingPathComponent("Tracks", isDirectory: true))
        let writer = makeWriter(trackBackup: trackBackup, log: OutcomeLog())
        let ids = (0 ..< 20).map { _ in UUID() }
        for id in ids {
            writer.enqueue(.track(rows(id)))
            writer.enqueue(.discardTrack(sessionId: id, coveredBy: nil))
        }

        await writer.drained()

        for id in ids {
            XCTAssertNil(trackBackup.retrieve(id), "an append landed after the discard queued behind it")
        }
    }

    /// A save right after the start: the first append, due at once, is still
    /// queued when the save marks the backup archived. The mark runs behind
    /// it, so the row is not left unarchived for Recover Lost Sessions.
    func testTheArchivedMarkRunsBehindAQueuedAppend() async {
        let rawBackup = RawRRBackup(directory: directory.appendingPathComponent("Raw", isDirectory: true))
        let trackBackup = WorkoutTrackBackup(directory: directory.appendingPathComponent("Tracks", isDirectory: true))
        let writer = makeWriter(trackBackup: trackBackup, log: OutcomeLog(), rawBackup: rawBackup)
        let id = UUID()
        let beats = (0 ..< 5).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: 1000, wallClockMs: Int64($0) * 1000) }

        writer.enqueue(.rawBeats(.init(points: beats, sessionId: id, deviceId: nil, captureDate: Date())))
        writer.enqueue(.markRawArchived(id))
        await writer.drained()

        XCTAssertEqual(rawBackup.existingIndexEntry(id)?.archived, true)
        XCTAssertFalse(rawBackup.unarchivedSessionIds.contains(id))
    }

    /// A pause write into a folder that refuses it reports not on disk; the
    /// same events written once the folder takes them report on disk.
    func testPauseEventsAreMarkedOnDiskOnlyWhenTheyAre() async throws {
        let tracks = directory.appendingPathComponent("Tracks", isDirectory: true)
        let trackBackup = WorkoutTrackBackup(directory: tracks)
        let log = OutcomeLog()
        let writer = makeWriter(trackBackup: trackBackup, log: log)
        let id = UUID()
        try FileManager.default.createDirectory(at: tracks, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tracks.path)

        writer.enqueue(.pauses(sessionId: id, events: pauses()))
        await writer.drained()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tracks.path)
        writer.enqueue(.pauses(sessionId: id, events: pauses()))
        await writer.drained()

        XCTAssertEqual(log.outcomes, [
            .pauses(sessionId: id, count: 1, onDisk: false),
            .pauses(sessionId: id, count: 1, onDisk: true)
        ])
        trackBackup.discard(id)
    }

    func testAFailedPauseWriteIsTriedAgain() {
        let recorder = WorkoutRecorder(core: collector.recordingCore, conversation: VoiceConversationController.shared, services: TestCollectorStores.workoutServices(in: directory))
        let id = UUID()
        recorder.capture.pauseBackupInFlight = true

        recorder.ticker.noteBackupOutcome(.pauses(sessionId: id, count: 2, onDisk: false))

        XCTAssertNil(recorder.capture.pauseEventsBackedUp[id], "events that never reached the disk were marked backed up")
        XCTAssertNotNil(recorder.capture.pauseBackupRetryAt)
        XCTAssertFalse(recorder.capture.pauseBackupInFlight)

        recorder.ticker.noteBackupOutcome(.pauses(sessionId: id, count: 2, onDisk: true))

        XCTAssertEqual(recorder.capture.pauseEventsBackedUp[id], 2)
        XCTAssertNil(recorder.capture.pauseBackupRetryAt)
    }

    func testRawBeatsAreDueOnlyOnceAMinute() {
        let backup = RawRRBackup(directory: directory.appendingPathComponent("Raw", isDirectory: true))
        let id = UUID()
        XCTAssertTrue(backup.isIncrementalBackupDue(sessionId: id), "a session with no backup yet is due")
        let beats = (0 ..< 10).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: 1000) }
        XCTAssertTrue(backup.incrementalBackup(points: beats, sessionId: id))
        XCTAssertFalse(backup.isIncrementalBackupDue(sessionId: id), "a backup written just now is not due again")
        XCTAssertTrue(backup.isIncrementalBackupDue(sessionId: UUID()))
    }
}
