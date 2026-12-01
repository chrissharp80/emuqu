@testable import Emuqu
import XCTest

/// A raw RR backup is removed only once it is older than the 90 days the
/// Trash keeps a deleted session and the night the archive keeps its
/// recording under holds at least as many beats, read from both files
/// (`RawBackupRetention`). The `archived` flag on its row decides nothing,
/// and a session the Trash still lists keeps its backup.
///
/// Everything runs over a temporary archive and backup folder.
final class RawBackupRetentionTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("RawBackupRetentionTests-\(UUID().uuidString)", isDirectory: true)
    /// The unlock notifications the store listens on, so the host app's own
    /// activation never runs a repair during a test.
    private let notifications = NotificationCenter()
    private lazy var archive = SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true))
    private lazy var rawBackup = RawRRBackup(
        directory: directory.appendingPathComponent("Backups", isDirectory: true), notificationCenter: notifications
    )
    private lazy var retention = RawBackupRetention(archive: archive, rawBackup: rawBackup)
    private let longAgo = Date().addingTimeInterval(-120 * 86_400)

    override func setUp() {
        super.setUp()
        rawBackup.waitForQueuedWork()
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    private func beats(_ count: Int) -> [RRPoint] {
        (0 ..< count).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: $0 % 2 == 0 ? 990 : 1010) }
    }

    /// A backup of `backupBeats` captured at `captured`, and, unless
    /// `nightBeats` is nil, the archived night under its id holding that many.
    private func recording(backupBeats: Int, nightBeats: Int?, captured: Date) throws -> UUID {
        let id = UUID()
        try rawBackup.backup(points: beats(backupBeats), sessionId: id, captureDate: captured)
        guard let nightBeats else { return id }
        let night = HRVSession(
            id: id, startDate: captured, endDate: captured.addingTimeInterval(8 * 3600), state: .complete, sessionType: .overnight,
            rrSeries: RRSeries(points: beats(nightBeats), sessionId: id, startDate: captured), analysisResult: nil, artifactFlags: nil
        )
        try archive.archive(night, skipSameNightMerge: true)
        return id
    }

    /// Of five backups only the old one whose night holds all its beats
    /// goes. An old one whose night holds fewer stays, flagged archived or
    /// not, as does one flagged archived with no night at all, and a young
    /// one whose night holds it whole.
    func testOnlyAnOldBackupItsNightHoldsWholeIsRemoved() throws {
        let covered = try recording(backupBeats: 300, nightBeats: 300, captured: longAgo)
        let nightLacksBeats = try recording(backupBeats: 300, nightBeats: 200, captured: longAgo.addingTimeInterval(86_400))
        let flaggedNotCovered = try recording(backupBeats: 300, nightBeats: 150, captured: longAgo.addingTimeInterval(2 * 86_400))
        let flaggedWithoutNight = try recording(backupBeats: 300, nightBeats: nil, captured: longAgo.addingTimeInterval(3 * 86_400))
        let young = try recording(backupBeats: 300, nightBeats: 300, captured: Date().addingTimeInterval(-10 * 86_400))
        rawBackup.markAsArchived(flaggedNotCovered)
        rawBackup.markAsArchived(flaggedWithoutNight)

        let removed = retention.purgeCoveredBackups()

        XCTAssertEqual(removed, 1)
        XCTAssertNil(try rawBackup.retrieve(covered), "an old backup its night holds whole was kept")
        XCTAssertEqual(try rawBackup.retrieve(nightLacksBeats)?.points.count, 300, "a backup holding beats its night lacks was removed")
        XCTAssertEqual(try rawBackup.retrieve(flaggedNotCovered)?.points.count, 300, "the archived flag removed a backup its night does not hold")
        XCTAssertEqual(try rawBackup.retrieve(flaggedWithoutNight)?.points.count, 300, "the archived flag removed a backup no night holds")
        XCTAssertEqual(try rawBackup.retrieve(young)?.points.count, 300, "a backup younger than 90 days was removed")
    }

    /// A copy the duplicate cleanup retired is marked deleted and kept under
    /// its keeper, which holds its beats: its backup is the Trash's to remove,
    /// not this rule's.
    func testABackupOfASessionMarkedDeletedIsLeftToTheTrash() throws {
        let keeper = try recording(backupBeats: 300, nightBeats: 300, captured: longAgo)
        let retired = try recording(backupBeats: 200, nightBeats: nil, captured: longAgo)
        archive.archiveLock.withLock { archive.state.recordFold(of: retired, into: keeper) }
        try archive.store.markAsDeleted(retired)
        let row = try XCTUnwrap(rawBackup.existingIndexEntry(retired))
        XCTAssertTrue(retention.isHeldByItsNight(row, removed: []), "Sanity: its keeper holds it")

        retention.purgeCoveredBackups()

        XCTAssertEqual(try rawBackup.retrieve(retired)?.points.count, 200, "the backup of a session in the Trash was removed")
        XCTAssertNil(try rawBackup.retrieve(keeper))
    }

    /// Nothing is removed while the backup index could not be read: a backup
    /// listed only since then is not all the folder holds.
    func testNothingIsRemovedWhileTheBackupIndexIsUnread() throws {
        let covered = try recording(backupBeats: 300, nightBeats: 300, captured: longAgo)
        rawBackup.indexLock.withLock { rawBackup.indexReadFailed = true }
        defer { rawBackup.indexLock.withLock { rawBackup.indexReadFailed = false } }

        XCTAssertEqual(retention.purgeCoveredBackups(), 0)
        XCTAssertEqual(try rawBackup.retrieve(covered)?.points.count, 300)
    }
}
