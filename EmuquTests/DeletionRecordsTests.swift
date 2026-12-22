@testable import Emuqu
import XCTest

/// A tombstone and its deletion time are written in one file, so a kill
/// between two writes cannot leave a deletion without its time, which would
/// lose to any restore made on another device. The times a build without
/// that file kept in `UserDefaults` are read once, for the ids the list
/// holds, and never written.
final class DeletionRecordsTests: XCTestCase {
    private static let legacyKey = "archive.deletionTimes"
    private var savedLegacyTimes: [String: Any]?
    private let archiveDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DeletionRecordsTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() {
        super.setUp()
        savedLegacyTimes = UserDefaults.standard.dictionary(forKey: Self.legacyKey)
        UserDefaults.standard.removeObject(forKey: Self.legacyKey)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.set(savedLegacyTimes, forKey: Self.legacyKey)
        if FileManager.default.fileExists(atPath: archiveDirectory.path) {
            try FileManager.default.removeItem(at: archiveDirectory)
        }
        try super.tearDownWithError()
    }

    private func openArchive() -> SessionArchive {
        SessionArchive(
            directory: archiveDirectory,
            sleepScheduleProvider: { SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0) },
            sessionMergeModeProvider: { .defaultGap },
            mergeGapProvider: { 4.5 * 3600 }
        )
    }

    private func storedRecords(of archive: SessionArchive) throws -> DeletionRecords {
        try JSONDecoder().decode(DeletionRecords.self, from: Data(contentsOf: archive.deletionRecordsFile))
    }

    private func plantLegacyList(_ ids: [UUID], times: [UUID: Date]) throws {
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.map(\.uuidString)).write(to: archiveDirectory.appendingPathComponent("deleted.json"))
        let stored = Dictionary(uniqueKeysWithValues: times.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) })
        UserDefaults.standard.set(stored, forKey: Self.legacyKey)
    }

    func testADeletionTimeIsWrittenWithItsTombstone() throws {
        let archive = openArchive()
        let id = UUID()
        try archive.store.markAsDeleted(id)
        let record = try XCTUnwrap(storedRecords(of: archive).deletions.first { $0.id == id })
        let deletedAt = try XCTUnwrap(record.deletedAt)
        XCTAssertEqual(deletedAt, Date().timeIntervalSince1970, accuracy: 5)
    }

    func testADeletionKeepsItsTimeAcrossARelaunchWithoutDefaults() throws {
        let id = UUID()
        try openArchive().store.markAsDeleted(id)
        XCTAssertNil(UserDefaults.standard.dictionary(forKey: Self.legacyKey), "the legacy key is never written")
        let relaunched = openArchive()
        XCTAssertTrue(relaunched.store.deletedIds.contains(id))
        XCTAssertNotNil(relaunched.store.deletionTime(of: id))
    }

    func testMigrationKeepsEveryRecordedTimeAndDropsOrphans() throws {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let (t, t2) = (Date(timeIntervalSince1970: 1_800_000_000), Date(timeIntervalSince1970: 1_800_000_500))
        try plantLegacyList([a, b], times: [a: t, c: t2])
        let archive = openArchive()
        archive.boot()
        XCTAssertEqual(archive.store.deletedIds, [a, b])
        XCTAssertEqual(archive.store.deletionTime(of: a), t)
        XCTAssertNil(archive.store.deletionTime(of: b))
        XCTAssertNil(archive.store.deletionTime(of: c), "a time with no tombstone is an orphan")
        XCTAssertEqual(try storedRecords(of: archive).ids, [a, b])
    }

    func testAnUndecodableRecordsFileFallsBackToTheCurrentDeletedList() throws {
        let (a, b, c) = (UUID(), UUID(), UUID())
        try plantLegacyList([a, b], times: [a: Date(timeIntervalSince1970: 1_800_000_000), c: Date(timeIntervalSince1970: 1_800_000_500)])
        openArchive().boot()
        try Data("not a list".utf8).write(to: archiveDirectory.appendingPathComponent(DeletionRecords.fileName))
        let relaunched = openArchive()
        XCTAssertEqual(relaunched.store.deletedIds, [a, b], "an orphan time does not bring back a deletion")
    }

    func testARaisedDeletionTimeIsSaved() throws {
        let id = UUID()
        let archive = openArchive()
        try archive.store.markAsDeleted(id)
        let raised = Date().addingTimeInterval(120)
        archive.store.raiseDeletionTime(id, to: raised)
        let relaunched = openArchive()
        let time = try XCTUnwrap(relaunched.store.deletionTime(of: id))
        XCTAssertEqual(time.timeIntervalSince1970, raised.timeIntervalSince1970, accuracy: 0.001)
    }

    func testDeletedJsonStillListsTheTombstones() throws {
        let id = UUID()
        let archive = openArchive()
        try archive.store.markAsDeleted(id)
        let listed = try JSONDecoder().decode([String].self, from: Data(contentsOf: archive.deletedIndexFile))
        XCTAssertTrue(listed.contains(id.uuidString))
    }

    /// `deletions.json` is written first and is the one that counts: when
    /// it cannot be written, the deletion is not made, in memory or in
    /// `deleted.json`.
    func testADeletionThatCannotBeSavedIsNotMade() throws {
        let archive = openArchive()
        try archive.store.markAsDeleted(UUID())
        let records = archive.deletionRecordsFile
        try FileManager.default.removeItem(at: records)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        let id = UUID()
        XCTAssertThrowsError(try archive.store.markAsDeleted(id))
        XCTAssertFalse(archive.store.deletedIds.contains(id))
        let listed = try JSONDecoder().decode([String].self, from: Data(contentsOf: archive.deletedIndexFile))
        XCTAssertFalse(listed.contains(id.uuidString))
    }

    /// A `deleted.json` that cannot be written (only older builds read it)
    /// does not undo a deletion `deletions.json` holds.
    func testAFailedOlderBuildListWriteKeepsTheDeletion() throws {
        let archive = openArchive()
        try archive.store.markAsDeleted(UUID())
        let deletedList = archive.deletedIndexFile
        try FileManager.default.removeItem(at: deletedList)
        try FileManager.default.createDirectory(at: deletedList, withIntermediateDirectories: true)
        let id = UUID()
        try archive.store.markAsDeleted(id)
        XCTAssertTrue(try storedRecords(of: archive).ids.contains(id))
    }

    /// `deletions.json` exists but cannot be read at launch (locked before
    /// the first unlock). The `UserDefaults` times, frozen at the migration,
    /// do not stand in: a session restored since stays restored once the
    /// file reads, and the file's time stands.
    func testAFrozenLegacyListDoesNotComeBackAfterAnUnreadableLaunch() throws {
        let (restored, deleted, new) = (UUID(), UUID(), UUID())
        let fileTime = Date(timeIntervalSince1970: 1_800_000_900)
        try plantLegacyList([deleted], times: [restored: Date(timeIntervalSince1970: 1_800_000_000), deleted: Date(timeIntervalSince1970: 1_800_000_100)])
        try writeRecords(DeletionRecords(ids: [deleted], times: [deleted: fileTime]))
        let saved = try Data(contentsOf: recordsFile)
        try FileManager.default.removeItem(at: recordsFile)
        try FileManager.default.createDirectory(at: recordsFile, withIntermediateDirectories: true)

        let archive = openArchive()
        try FileManager.default.removeItem(at: recordsFile)
        try saved.write(to: recordsFile)
        try archive.store.markAsDeleted(new)

        XCTAssertEqual(archive.store.deletedIds, [deleted, new])
        XCTAssertEqual(archive.store.deletionTime(of: deleted), fileTime)
    }

    /// `deletions.json` unreadable at launch, then readable but not
    /// decodable: `deleted.json`, which holds the same ids, is merged, so
    /// the next save does not write a partial list over both.
    func testAnUndecodableRecordsFileAtTheRetryFallsBackToTheDeletedList() throws {
        let (a, b, new) = (UUID(), UUID(), UUID())
        try plantLegacyList([a, b], times: [:])
        try FileManager.default.createDirectory(at: recordsFile, withIntermediateDirectories: true)

        let archive = openArchive()
        try FileManager.default.removeItem(at: recordsFile)
        try Data("not a list".utf8).write(to: recordsFile)
        try archive.store.markAsDeleted(new)

        XCTAssertEqual(archive.store.deletedIds, [a, b, new])
        XCTAssertEqual(try storedRecords(of: archive).ids, [a, b, new])
    }

    /// An older build ran after this one and changed `deleted.json`, the only
    /// list it reads and writes: that list stands, with this file's times.
    func testAnOlderBuildsNewerDeletedListStands() throws {
        let (kept, restoredByOlderBuild, deletedByOlderBuild) = (UUID(), UUID(), UUID())
        let keptTime = Date(timeIntervalSince1970: 1_800_000_000)
        try plantLegacyList([kept, deletedByOlderBuild], times: [deletedByOlderBuild: Date(timeIntervalSince1970: 1_800_000_500)])
        try writeRecords(DeletionRecords(ids: [kept, restoredByOlderBuild], times: [kept: keptTime]))
        let deletedList = archiveDirectory.appendingPathComponent("deleted.json")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: recordsFile.path)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: deletedList.path)

        let archive = openArchive()

        XCTAssertEqual(archive.store.deletedIds, [kept, deletedByOlderBuild])
        XCTAssertEqual(archive.store.deletionTime(of: kept), keptTime)
        XCTAssertNotNil(archive.store.deletionTime(of: deletedByOlderBuild))
    }

    private var recordsFile: URL {
        archiveDirectory.appendingPathComponent(DeletionRecords.fileName)
    }

    private func writeRecords(_ records: DeletionRecords) throws {
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: recordsFile)
    }
}
