@testable import Emuqu
import XCTest

/// Tests for CloudKitSyncState — the extracted persistence layer for sync tracking.
final class CloudKitSyncStateTests: XCTestCase {
    // A unique directory per test, created when first read. The UUID is what
    // keeps two tests from sharing a path.
    private lazy var tempDir: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudKitSyncStateTests_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private func makeSyncState() -> CloudKitSyncState {
        let url = tempDir.appendingPathComponent("sync_state.json")
        return CloudKitSyncState(syncStateURL: url)
    }

    // MARK: - Upload State Round-Trip

    func testSaveAndLoadSyncState() {
        var state = makeSyncState()
        state.loadAll()
        let id1 = UUID()
        let id2 = UUID()

        state.uploadedSessionIds = [id1, id2]
        state.saveSyncState()

        var loaded = makeSyncState()
        loaded.loadAll()

        XCTAssertEqual(loaded.uploadedSessionIds.count, 2)
        XCTAssertTrue(loaded.uploadedSessionIds.contains(id1))
        XCTAssertTrue(loaded.uploadedSessionIds.contains(id2))
    }

    // MARK: - Unreadable sync state

    private var unreadableURL: URL { tempDir.appendingPathComponent("sync_state.unreadable.json") }

    private func plantUnreadableSyncState() throws {
        try Data("not json".utf8).write(to: tempDir.appendingPathComponent("sync_state.json"))
    }

    func testAnUnreadableSyncStateIsKeptAsideAndNotWrittenOver() throws {
        try plantUnreadableSyncState()
        var state = makeSyncState()
        state.loadAll()
        XCTAssertTrue(state.uploadedSetUnknown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("sync_state.json").path))
        state.uploadedSessionIds = [UUID()]
        state.saveSyncState()
        XCTAssertEqual(try Data(contentsOf: unreadableURL), Data("not json".utf8))
    }

    func testTheUnknownSetSurvivesARelaunch() throws {
        try plantUnreadableSyncState()
        var first = makeSyncState()
        first.loadAll()
        first.saveSyncState()
        var relaunched = makeSyncState()
        relaunched.loadAll()
        XCTAssertTrue(relaunched.uploadedSetUnknown)
    }

    func testRebuildCountsOnlyArchivedSessionsICloudHolds() throws {
        try plantUnreadableSyncState()
        let (a, b, c) = (UUID(), UUID(), UUID())
        var state = makeSyncState()
        state.loadAll()
        state.rebuildUploadedSet(inCloud: [a, c], archived: [a, b])
        XCTAssertEqual(state.uploadedSessionIds, [a])
        XCTAssertFalse(state.uploadedSetUnknown)
    }

    /// A session queued to upload again (an edit iCloud holds an older copy
    /// of) is not marked uploaded by the rebuild, so the push still sends it.
    func testRebuildLeavesASessionQueuedToUploadAgainPending() throws {
        try plantUnreadableSyncState()
        let (edited, other) = (UUID(), UUID())
        var state = makeSyncState()
        state.loadAll()
        state.markRemoved(edited)
        state.rebuildUploadedSet(inCloud: [edited, other], archived: [edited, other])
        XCTAssertEqual(state.uploadedSessionIds, [other])
        XCTAssertTrue(state.pendingUploadIds.contains(edited))
    }

    func testTheKeptFileGoesOnceTheRebuiltSetIsSaved() throws {
        try plantUnreadableSyncState()
        let id = UUID()
        var state = makeSyncState()
        state.loadAll()
        state.dropUnreadableSyncState()
        XCTAssertTrue(FileManager.default.fileExists(atPath: unreadableURL.path), "kept while the set is unknown")
        state.rebuildUploadedSet(inCloud: [id], archived: [id])
        state.saveSyncState()
        state.dropUnreadableSyncState()
        XCTAssertFalse(FileManager.default.fileExists(atPath: unreadableURL.path))
        var relaunched = makeSyncState()
        relaunched.loadAll()
        XCTAssertFalse(relaunched.uploadedSetUnknown)
        XCTAssertEqual(relaunched.uploadedSessionIds, [id])
    }

    // MARK: - Pending Queue Round-Trip

    func testSaveAndLoadPendingQueue() {
        var state = makeSyncState()
        state.loadAll()
        let id = UUID()

        state.pendingUploadIds = [id]
        state.savePendingQueue()

        var loaded = makeSyncState()
        loaded.loadAll()

        XCTAssertEqual(loaded.pendingUploadIds.count, 1)
        XCTAssertTrue(loaded.pendingUploadIds.contains(id))
    }

    /// A save before the load would replace the file with the near-empty
    /// in-memory set; it is held, and the load keeps the early mark.
    func testSaveBeforeLoadKeepsFileAndLoadMergesEarlyMarks() {
        var state = makeSyncState()
        state.loadAll()
        let stored = UUID()
        state.uploadedSessionIds = [stored]
        state.saveSyncState()

        var early = makeSyncState()
        let marked = UUID()
        early.markUploaded(marked)
        early.saveSyncState()
        early.loadAll()

        XCTAssertEqual(early.uploadedSessionIds, [stored, marked])
        var reloaded = makeSyncState()
        reloaded.loadAll()
        XCTAssertEqual(reloaded.uploadedSessionIds, [stored])
    }

    // MARK: - Mutation Helpers

    func testMarkUploadedMovesFromPendingToUploaded() {
        var state = makeSyncState()
        let id = UUID()

        state.pendingUploadIds = [id]
        state.uploadFailureCounts[id] = 3

        state.markUploaded(id)

        XCTAssertTrue(state.uploadedSessionIds.contains(id))
        XCTAssertFalse(state.pendingUploadIds.contains(id))
        XCTAssertNil(state.uploadFailureCounts[id])
    }

    func testMarkFailedAddsToPendingAndIncrementsCount() {
        var state = makeSyncState()
        let id = UUID()

        state.markFailed(id)
        XCTAssertTrue(state.pendingUploadIds.contains(id))
        XCTAssertEqual(state.uploadFailureCounts[id], 1)

        state.markFailed(id)
        XCTAssertEqual(state.uploadFailureCounts[id], 2)
    }

    func testMarkRemovedClearsFromUploaded() {
        var state = makeSyncState()
        let id = UUID()

        state.uploadedSessionIds = [id]
        state.markRemoved(id)

        XCTAssertFalse(state.uploadedSessionIds.contains(id))
        // Pending too, so a pull that finds the older copy in iCloud does not
        // mark the local change uploaded before it has gone up.
        XCTAssertTrue(state.pendingUploadIds.contains(id))
    }

    /// A deleted session has nothing left to push. Left pending, it is
    /// retried, fails to retrieve, and is retried again every cycle.
    func testMarkDeletedLeavesNothingToPush() {
        var state = makeSyncState()
        let id = UUID()

        state.uploadedSessionIds = [id]
        state.markFailed(id)
        state.markDeleted(id)

        XCTAssertFalse(state.uploadedSessionIds.contains(id))
        XCTAssertFalse(state.pendingUploadIds.contains(id))
        XCTAssertNil(state.uploadFailureCounts[id])
    }

    /// The server version a session's copy matches survives a relaunch, and
    /// a deletion forgets it.
    func testRecordVersionsRoundTripAndADeletionForgetsOne() {
        var state = makeSyncState()
        state.loadAll()
        let kept = UUID()
        let deleted = UUID()
        state.noteRecordVersion("v1", of: kept)
        state.noteRecordVersion("v2", of: deleted)
        state.noteRecordVersion(nil, of: kept)
        state.markDeleted(deleted)
        state.saveSyncState()

        var loaded = makeSyncState()
        loaded.loadAll()

        XCTAssertEqual(loaded.recordVersions[kept], "v1", "a save that returned no tag replaced the known version")
        XCTAssertNil(loaded.recordVersions[deleted])
    }

    // MARK: - Empty State

    func testLoadAllWithNoFilesStartsEmpty() {
        var state = makeSyncState()
        state.loadAll()

        XCTAssertTrue(state.uploadedSessionIds.isEmpty)
        XCTAssertTrue(state.pendingUploadIds.isEmpty)
        XCTAssertTrue(state.uploadFailureCounts.isEmpty)
    }

    // MARK: - Corrupted Data

    func testLoadSyncStateHandlesCorruptedFile() {
        var state = makeSyncState()

        // Write garbage to the sync state file
        let url = tempDir.appendingPathComponent("sync_state.json")
        try? Data("not json".utf8).write(to: url)

        state.loadAll()
        XCTAssertTrue(state.uploadedSessionIds.isEmpty, "Should start empty when file is corrupted")
    }

    // MARK: - A write that did not land

    /// A save that cannot write its file is remembered, so the sync that made
    /// it is not reported as done; the next save that lands clears it.
    func testAFailedWriteIsRememberedUntilAWriteLands() throws {
        var state = makeSyncState()
        state.loadAll()
        state.uploadedSessionIds = [UUID()]
        try FileManager.default.removeItem(at: tempDir)
        // A file where the folder was: every write into it fails.
        try Data().write(to: tempDir)

        state.saveSyncState()
        XCTAssertTrue(state.hasUnsavedBookkeeping, "a write that failed was not noted")

        try FileManager.default.removeItem(at: tempDir)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        state.saveSyncState()
        XCTAssertFalse(state.hasUnsavedBookkeeping, "a write that landed left the failure noted")
    }

    /// Another state's failed write is not this one's.
    func testAFailedWriteBelongsToItsOwnFiles() throws {
        var state = makeSyncState()
        state.loadAll()
        let other = CloudKitSyncState(syncStateURL: tempDir.appendingPathComponent("missing", isDirectory: true).appendingPathComponent("sync_state.json"))
        var loadedOther = other
        loadedOther.loadAll()
        loadedOther.savePendingQueue()

        XCTAssertTrue(loadedOther.hasUnsavedBookkeeping)
        XCTAssertFalse(state.hasUnsavedBookkeeping)
    }
}
