import CloudKit
@testable import Emuqu
import XCTest

/// A failed iCloud save is retried, stops every upload, holds one session
/// back, or does nothing, by its `CKError.Code`; and Settings is never
/// "Up to date" while uploads are stopped or a session is held back.
@MainActor
final class CloudErrorKindTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("CloudErrorKindTests-\(UUID().uuidString)", isDirectory: true)
    private let ownedSettings = TestOwned<SettingsManager>()
    private var settings: SettingsManager {
        ownedSettings {
            SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        }
    }
    private lazy var archive = SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true))
    private let ownedManager = TestOwned<CloudKitSyncManager>()
    private var manager: CloudKitSyncManager {
        ownedManager {
            CloudKitSyncManager.isolated(archive: archive, directory: directory, settings: settings)
        }
    }
    private var hostSyncDefaults: HostDefaults?
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        hostSyncDefaults = HostDefaults.setAside(HostDefaults.cloudSyncBookkeeping)
    }

    override func tearDown() async throws {
        defer { ownedSettings.release() }
        defer { ownedManager.release() }
        hostSyncDefaults?.restore()
        _ = settings.flushPendingWritesSynchronously()
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func ckError(_ code: CKError.Code, retryAfter: Double? = nil) -> Error {
        var info: [String: Any] = [NSLocalizedDescriptionKey: "test"]
        if let retryAfter { info[CKErrorRetryAfterKey] = retryAfter }
        return CKError(_nsError: NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: info))
    }

    // MARK: - The table

    func testTransientCodesAndUnlistedCodesRetry() {
        for code: CKError.Code in [.networkUnavailable, .networkFailure, .serverResponseLost, .zoneBusy, .internalError, .assetFileNotFound, .batchRequestFailed] {
            XCTAssertEqual(CloudErrorKind.of(ckError(code), now: now), .transient, "\(code.rawValue)")
        }
        XCTAssertEqual(CloudErrorKind.of(URLError(.timedOut), now: now), .transient)
    }

    func testRecordRefusalsAreHeldBackAndCancelDoesNothing() {
        for code: CKError.Code in [.limitExceeded, .permissionFailure, .invalidArguments, .serverRejectedRequest, .constraintViolation] {
            XCTAssertEqual(CloudErrorKind.of(ckError(code), now: now), .heldBack, "\(code.rawValue)")
        }
        XCTAssertEqual(CloudErrorKind.of(ckError(.operationCancelled), now: now), CloudErrorKind.none)
    }

    func testContainerWideCodesStopWithTheirResume() {
        XCTAssertEqual(stop(.quotaExceeded)?.resume, .nextSync)
        XCTAssertEqual(stop(.notAuthenticated)?.resume, .accountChange)
        XCTAssertEqual(stop(.accountTemporarilyUnavailable)?.resume, .accountChange)
        XCTAssertEqual(stop(.badContainer)?.resume, .nextLaunch)
        XCTAssertEqual(stop(.requestRateLimited, retryAfter: 30)?.resume, .after(now.addingTimeInterval(30)))
    }

    /// No `CKErrorRetryAfterKey`: the stop ends at the next sync, not after
    /// an invented wait.
    func testARateLimitWithoutRetryAfterResumesAtTheNextSync() {
        XCTAssertEqual(stop(.requestRateLimited)?.resume, .nextSync)
        XCTAssertEqual(stop(.serviceUnavailable)?.resume, .nextSync)
    }

    func testAStopEndsOnlyWhenItsResumeComes() throws {
        let timed = try XCTUnwrap(stop(.serviceUnavailable, retryAfter: 60))
        XCTAssertTrue(timed.holds(at: now.addingTimeInterval(59)))
        XCTAssertFalse(timed.holds(at: now.addingTimeInterval(60)))
        XCTAssertFalse(try XCTUnwrap(stop(.quotaExceeded)).survivesSyncStart(at: now))
        XCTAssertTrue(try XCTUnwrap(stop(.notAuthenticated)).survivesSyncStart(at: now))
    }

    private func stop(_ code: CKError.Code, retryAfter: Double? = nil) -> PushStop? {
        guard case let .containerWide(stop) = CloudErrorKind.of(ckError(code, retryAfter: retryAfter), now: now) else { return nil }
        return stop
    }

    // MARK: - What the push does with each kind

    func testStorageFullStopsTheCycleWithoutCountingAFailure() async {
        let id = UUID()
        let stopsCycle = await manager.handleSaveFailure(ckError(.quotaExceeded), sessionId: id)

        XCTAssertTrue(stopsCycle)
        XCTAssertNil(manager.state.uploadFailureCounts[id], "a container-wide stop counted as this session's failure")
        XCTAssertEqual(manager.lastPushErrorMessage, CloudSyncMessages.storageFull)
        XCTAssertNotNil(manager.pushStop)
    }

    func testARefusedRecordIsHeldBackAndTheSyncIsNotUpToDate() async {
        let id = UUID()
        let stopsCycle = await manager.handleSaveFailure(ckError(.limitExceeded), sessionId: id)

        XCTAssertFalse(stopsCycle)
        XCTAssertEqual(manager.heldBackCount, 1)
        XCTAssertFalse(manager.outstandingUploadIds.contains(id), "a held-back session is tried again every sync")
        XCTAssertFalse(manager.isUpToDate, "Settings reads Up to date while a session is held back")
    }

    func testAStopThatOutlivesTheSyncIsShownAsTheSyncsError() {
        manager.pushStop = stop(.notAuthenticated)
        manager.carryPushStopIntoSync(at: now)
        XCTAssertEqual(manager.lastPushErrorMessage, CloudSyncMessages.notSignedIn)

        manager.pushStop = stop(.quotaExceeded)
        manager.lastPushErrorMessage = nil
        manager.carryPushStopIntoSync(at: now)
        XCTAssertNil(manager.pushStop, "a next-sync stop held past the sync start")
        XCTAssertNil(manager.lastPushErrorMessage)
    }

    func testATransientFailureStillCountsTowardsTheRetry() async {
        let id = UUID()
        _ = await manager.handleSaveFailure(ckError(.networkFailure), sessionId: id)
        XCTAssertEqual(manager.state.uploadFailureCounts[id], 1)
        XCTAssertNil(manager.pushStop)
    }
}
