import CoreLocation
@testable import Emuqu
import XCTest

/// The sensor trace in the crash backup: written beside the other streams,
/// read back, rebuilt into a recovered workout, and counted before a backup
/// is retired.
@MainActor
final class WorkoutSensorTraceBackupTests: XCTestCase {
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WorkoutSensorTraceBackupTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory.appendingPathComponent("archive", isDirectory: true))
    private let start = Date().addingTimeInterval(-2 * 3600).rounded()

    override func setUp() async throws {
        try await super.setUp()
        isolateFromHostRecordingState()
    }

    override func tearDown() async throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that wrote nothing leaves no directory to remove.
        }
        try await super.tearDown()
    }

    private func fix(at offset: Double) -> WorkoutTrackBackup.PersistedFix {
        WorkoutTrackBackup.PersistedFix(CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 47 + offset * 0.000_01, longitude: 8), altitude: 400,
            horizontalAccuracy: 5, verticalAccuracy: 3, course: 0, courseAccuracy: 5,
            speed: 1.3, speedAccuracy: 0.3, timestamp: start.addingTimeInterval(offset)
        ))
    }

    private func reading(at offset: Double, meters: Double) -> WorkoutTrackBackup.PersistedBaro {
        WorkoutTrackBackup.PersistedBaro(timestamp: start.addingTimeInterval(offset), altitudeMeters: meters)
    }

    // MARK: - Backup streams

    func testTheSensorStreamsAreBackedUpAndReadBack() throws {
        let backup = WorkoutTrackBackup(directory: directory.appendingPathComponent("tracks", isDirectory: true))
        let id = UUID()
        backup.appendIncremental(sessionId: id, sport: .hike, startDate: start, track: [], samples: [], healthKitHROffsets: [], barometricSamples: [])
        let fixes = (0 ..< 5).map { fix(at: Double($0)) }
        let readings = [reading(at: 0, meters: 0), reading(at: 2, meters: 1.5)]

        XCTAssertTrue(backup.appendSensorStreams(sessionId: id, fixes: Array(fixes.prefix(3)), barometer: readings))
        XCTAssertTrue(backup.appendSensorStreams(sessionId: id, fixes: fixes, barometer: readings), "the new tail is appended")
        XCTAssertFalse(backup.appendSensorStreams(sessionId: id, fixes: fixes, barometer: readings), "nothing new, nothing written")

        let recovered = try XCTUnwrap(backup.retrieve(id))
        XCTAssertEqual(recovered.sensorFixes.map(\.timestamp), fixes.map(\.timestamp))
        XCTAssertEqual(recovered.sensorFixes.compactMap(\.speedAccuracy), Array(repeating: 0.3, count: 5))
        XCTAssertEqual(recovered.sensorBarometer.map(\.altitudeMeters), [0, 1.5])
        XCTAssertTrue(backup.discard(id))
    }

    /// The tags chosen at the start survive a crash, a change replaces
    /// them, clearing removes them and a discard takes them with the rest.
    func testTheEffortTagsAreBackedUpReplacedAndDiscarded() throws {
        let backup = WorkoutTrackBackup(directory: directory.appendingPathComponent("tracks", isDirectory: true))
        let id = UUID()
        backup.recordEffortTags(WorkoutEffortTags(surface: .road, packKg: nil, usedPoles: nil), sessionId: id)
        backup.waitForQueuedWork()
        let early = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("tracks").path)
        XCTAssertFalse(early.contains { $0.hasPrefix(id.uuidString) }, "nothing is written before the header")
        backup.appendIncremental(sessionId: id, sport: .hike, startDate: start, track: [], samples: [], healthKitHROffsets: [], barometricSamples: [])
        XCTAssertEqual(try XCTUnwrap(backup.retrieve(id)).effortTags, WorkoutEffortTags(surface: .road, packKg: nil, usedPoles: nil), "tags chosen before the header arrive with it")
        backup.recordEffortTags(WorkoutEffortTags(surface: .trail, packKg: 8, usedPoles: true), sessionId: id)
        backup.recordEffortTags(WorkoutEffortTags(surface: .trail, packKg: 12, usedPoles: true), sessionId: id)
        XCTAssertEqual(try XCTUnwrap(backup.retrieve(id)).effortTags, WorkoutEffortTags(surface: .trail, packKg: 12, usedPoles: true))
        backup.recordEffortTags(nil, sessionId: id)
        XCTAssertNil(try XCTUnwrap(backup.retrieve(id)).effortTags)
        backup.recordEffortTags(WorkoutEffortTags(surface: nil, packKg: 5, usedPoles: nil), sessionId: id)
        XCTAssertTrue(backup.discard(id))
        XCTAssertNil(backup.retrieve(id))
        backup.waitForQueuedWork()
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("tracks").path)
        XCTAssertFalse(left.contains { $0.hasPrefix(id.uuidString) }, "the tags go with the backup")
    }

    func testABackupWrittenBeforeTheTraceHasNoSensorStreams() throws {
        let backup = WorkoutTrackBackup(directory: directory.appendingPathComponent("tracks", isDirectory: true))
        let id = UUID()
        backup.appendIncremental(
            sessionId: id, sport: .run, startDate: start, track: [fix(at: 0)], samples: [], healthKitHROffsets: [], barometricSamples: []
        )

        let recovered = try XCTUnwrap(backup.retrieve(id))

        XCTAssertEqual(recovered.track.count, 1)
        XCTAssertTrue(recovered.sensorFixes.isEmpty)
        XCTAssertTrue(recovered.sensorBarometer.isEmpty)
    }

    // MARK: - Retiring a backup

    private func recovered(fixes: [WorkoutTrackBackup.PersistedFix], barometer: [WorkoutTrackBackup.PersistedBaro]) -> WorkoutTrackBackup.Recovered {
        WorkoutTrackBackup.Recovered(
            header: .init(sessionId: UUID(), sport: .hike, startDate: start, createdAt: start),
            track: [], samples: [], healthKitHROffsets: [], barometricSamples: [], pauseEvents: [],
            sensorFixes: fixes, sensorBarometer: barometer, effortTags: nil
        )
    }

    private func archived(trace: WorkoutSensorTrace?) -> HRVSession {
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(600)
        var metadata = WorkoutMetadata(sport: .hike)
        metadata.sensorTrace = trace
        session.workoutMetadata = metadata
        return session
    }

    func testABackupWhoseTraceTheArchiveLacksIsKept() {
        let backup = recovered(fixes: [fix(at: 0), fix(at: 1)], barometer: [reading(at: 0, meters: 0)])

        let missing = WorkoutBackupCoverage.missingStreams(of: backup, in: archived(trace: nil), trackReplaced: false)

        XCTAssertEqual(missing, ["sensor trace"])
    }

    func testABackupWhoseTraceTheArchiveHoldsCanGo() {
        let fixes = [fix(at: 0), fix(at: 1), fix(at: 900)]
        let barometer = [reading(at: 0, meters: 0)]
        let trace = WorkoutSensorTrace.recorded(fixes: fixes, barometer: barometer, start: start, end: start.addingTimeInterval(600))

        let missing = WorkoutBackupCoverage.missingStreams(of: recovered(fixes: fixes, barometer: barometer), in: archived(trace: trace), trackReplaced: false)

        XCTAssertEqual(missing, [], "a fix after the workout's end is not one the archive has to hold")
    }

    // MARK: - Recovery

    private func recover(_ id: UUID, backup: WorkoutTrackBackup, collector: RRCollector) async -> HRVSession? {
        await WorkoutRecoveryService.recover(
            sessionId: id, reason: .appCrashed, archive: archive, rawBackup: collector.recovery.rawBackup,
            cloudSyncManager: collector.recovery.cloudSyncManager, workoutTrackBackup: backup,
            savedRouteStore: collector.recovery.services.savedRouteStore, settingsManager: collector.recovery.settingsManager
        )?.session
    }

    /// A crashed ride is rebuilt with every fix and raw barometer reading its
    /// backup holds up to the recovered end.
    func testARecoveredWorkoutCarriesTheTraceFromItsBackup() async throws {
        let collector = RRCollector.withoutCloudAcceptance(polarManager: PolarManager(), archive: archive)
        let backup = collector.recovery.services.workoutTrackBackup
        let id = UUID()
        defer { backup.discard(id) }
        let samples = (1 ... 600).map { WorkoutSample(offsetSec: $0, heartRate: 130) }
        backup.appendIncremental(sessionId: id, sport: .bike, startDate: start, track: [], samples: samples, healthKitHROffsets: [], barometricSamples: [])
        let fixes = stride(from: 0.0, through: 590, by: 10).map(fix(at:))
        backup.appendSensorStreams(sessionId: id, fixes: fixes, barometer: [reading(at: 5, meters: 0), reading(at: 300, meters: 12.5)])

        let recovered = await recover(id, backup: backup, collector: collector)
        let session = try XCTUnwrap(recovered)

        let trace = try XCTUnwrap(session.workoutMetadata?.sensorTrace)
        XCTAssertEqual(trace.fixes.count, fixes.count)
        XCTAssertEqual(trace.fixes.last?.seconds ?? 0, 590, accuracy: 0.01)
        XCTAssertEqual(trace.barometer.map(\.meters), [0, 12.5])
    }

    func testAWorkoutRecoveredFromAnOlderBackupHasNoTrace() async throws {
        let collector = RRCollector.withoutCloudAcceptance(polarManager: PolarManager(), archive: archive)
        let backup = collector.recovery.services.workoutTrackBackup
        let id = UUID()
        defer { backup.discard(id) }
        let samples = (1 ... 600).map { WorkoutSample(offsetSec: $0, heartRate: 130) }
        backup.appendIncremental(sessionId: id, sport: .bike, startDate: start, track: [], samples: samples, healthKitHROffsets: [], barometricSamples: [])

        let recovered = await recover(id, backup: backup, collector: collector)
        let session = try XCTUnwrap(recovered)

        XCTAssertNil(session.workoutMetadata?.sensorTrace)
        XCTAssertEqual(session.workoutMetadata?.samples?.count, 600, "the rest recovers as it did")
    }

    // MARK: - Carrying the user's tags through a rebuild

    func testARebuildKeepsTheTagsTheUserEditedOnTheArchivedCopy() {
        var old = archived(trace: nil)
        old.workoutMetadata?.effortTags = WorkoutEffortTags(surface: .grass, packKg: 6, usedPoles: false)
        var rebuilt = archived(trace: nil)
        rebuilt.workoutMetadata?.effortTags = WorkoutEffortTags(surface: .trail)

        WorkoutRecoveryService.carryForward(from: old, into: &rebuilt)

        XCTAssertEqual(rebuilt.workoutMetadata?.effortTags, WorkoutEffortTags(surface: .grass, packKg: 6, usedPoles: false))
    }
}

private extension Date {
    /// Whole seconds, so ISO 8601 lines in the backup read back the same time.
    func rounded() -> Date {
        Date(timeIntervalSince1970: timeIntervalSince1970.rounded())
    }
}
