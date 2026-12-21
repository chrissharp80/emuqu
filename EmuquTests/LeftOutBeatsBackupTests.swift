@testable import Emuqu
import Foundation
import XCTest

/// The beats a workout's trim or window cut left out (`keepDroppedBeats`)
/// are kept as a Lost Sessions backup dated at that workout's start. They
/// never stand for a strap recording begun near that start being saved, also
/// once the index is read back from disk or a fuller file of them is
/// adopted. They are still Lost Sessions entries, and counted as such.
final class LeftOutBeatsBackupTests: XCTestCase {
    /// A store in a folder of its own, removed after the test.
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("LeftOutBeatsBackupTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    func testLeftOutBeatsNeverStandForASavedRecording() throws {
        let backup = RawRRBackup(directory: directory, notificationCenter: NotificationCenter())
        backup.waitForQueuedWork()
        let workoutStart = Date(timeIntervalSince1970: 1_800_000_000)
        let kept = backup.keepDroppedBeats(points(50), leftOutOf: UUID(), workoutStart: workoutStart, deviceId: nil)
        guard case let .kept(tailId) = kept else { return XCTFail("the left-out beats were not written") }

        let reopened = RawRRBackup(directory: directory, notificationCenter: NotificationCenter())
        reopened.waitForQueuedWork()
        for store in [backup, reopened] {
            XCTAssertFalse(store.holdsBackup(capturedWithin: 30 * 60, of: workoutStart.addingTimeInterval(10 * 60)))
            XCTAssertEqual(store.unarchivedBackupCount, 1, "counted as a Lost Sessions entry")
            XCTAssertEqual(store.unarchivedSessionIds, [tailId], "still listed in Lost Sessions")
        }
    }

    /// A recording's own backup near the same start still stands for it.
    func testARecordingsOwnBackupStillStandsForIt() throws {
        let backup = RawRRBackup(directory: directory, notificationCenter: NotificationCenter())
        backup.waitForQueuedWork()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try backup.backup(points: points(50), sessionId: UUID(), captureDate: start)

        XCTAssertTrue(backup.holdsBackup(capturedWithin: 30 * 60, of: start.addingTimeInterval(10 * 60)))
        XCTAssertEqual(backup.unarchivedBackupCount, 1)
    }

    /// A short left-out backup whose fuller unindexed file the Lost Sessions
    /// scan adopts (`beatCountAfterAdoptingFullerFile`) stays marked as left
    /// out, so it still never stands for a saved recording.
    @MainActor
    func testAnAdoptedFullerFileStaysLeftOut() async throws {
        let backup = RawRRBackup(directory: directory.appendingPathComponent("Backups", isDirectory: true), notificationCenter: NotificationCenter())
        backup.waitForQueuedWork()
        let workoutId = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        guard case let .kept(tailId) = backup.keepDroppedBeats(points(50), leftOutOf: workoutId, workoutStart: start, deviceId: nil) else {
            return XCTFail("the left-out beats were not written")
        }
        try plantFullerFile(of: tailId, beats: 130, leftOutOf: workoutId, captureDate: start, in: backup)

        _ = await recoveryService(over: backup).checkForLostSessions()

        let row = try XCTUnwrap(backup.existingIndexEntry(tailId))
        XCTAssertEqual(row.beatCount, 130, "the fuller file was adopted")
        XCTAssertEqual(row.leftOutOf, workoutId)
        XCTAssertFalse(backup.holdsBackup(capturedWithin: 30 * 60, of: start.addingTimeInterval(10 * 60)))
    }

    private func points(_ count: Int) -> [RRPoint] {
        (0 ..< count).map { RRPoint(t_ms: Int64($0) * 800, rr_ms: 800) }
    }

    /// A later, fuller one-shot file of `id` that no index row names, as a
    /// write killed before its index save leaves it.
    private func plantFullerFile(of id: UUID, beats: Int, leftOutOf: UUID, captureDate: Date, in backup: RawRRBackup) throws {
        let indexedName = try XCTUnwrap(backup.existingIndexEntry(id)?.fileName)
        let url = backup.backupDirectory.appendingPathComponent("\(id.uuidString)_\(OneShotBackupName.writtenMs(indexedName) + 1).json")
        let all = points(beats)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let entry = RawRRBackup.BackupEntry(
            id: id, captureDate: captureDate, deviceId: nil, points: all, hash: try RawRRBackup.integrityHash(of: all), leftOutOf: leftOutOf
        )
        try encoder.encode(entry).write(to: url)
    }

    /// A recovery service over `backup` and an empty archive of this test's
    /// own, reading no iCloud backups.
    @MainActor
    private func recoveryService(over backup: RawRRBackup) -> SessionRecoveryService {
        let service = SessionRecoveryService(
            archive: SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true)),
            rawBackup: backup, artifactDetector: ArtifactDetector(), windowSelector: WindowSelector(), cloudSyncManager: .shared,
            baselineTracker: BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json")),
            settingsManager: .shared,
            breadcrumbStore: BreadcrumbStore(fileURL: directory.appendingPathComponent("Breadcrumbs/active.json")),
            workoutTrackBackup: WorkoutTrackBackup(directory: directory.appendingPathComponent("WorkoutBackup", isDirectory: true))
        )
        service.fetchCloudBackups = { nil }
        return service
    }
}
