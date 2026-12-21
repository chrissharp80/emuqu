import CloudKit
import CryptoKit
@testable import Emuqu
import XCTest

/// A session this device holds but cannot open, quarantined by the push,
/// and its iCloud copy (`CloudPullCoordinator.restoreUnopenableCopy`), on a
/// sync manager of the test's own over a temporary archive.
///
/// The iCloud copy replaces the held file only when the held file still
/// fails and the iCloud copy opens, and the held bytes are first kept in
/// `QuarantinedDuplicates/`: a held copy that opens is never written over, a
/// held file is never changed when the iCloud copy does not open either, and
/// a held file the locked phone refused is left for a later pull.
///
/// No record here comes from or goes to iCloud: each is built in memory.
@MainActor
final class CloudPullUnopenableCopyTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("CloudPullUnopenableCopyTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archiveDirectory = directory.appendingPathComponent("Archive", isDirectory: true)
    private lazy var archive = SessionArchive(directory: archiveDirectory)
    private let ownedManager = TestOwned<CloudKitSyncManager>()
    private var manager: CloudKitSyncManager {
        ownedManager {
            CloudKitSyncManager.isolated(archive: archive, directory: directory)
        }
    }
    private let zone = CKRecordZone.ID(zoneName: "CloudPullUnopenableCopyTests", ownerName: CKCurrentUserDefaultName)
    private var hostDefaults: HostDefaults?

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        hostDefaults = HostDefaults.setAside(HostDefaults.cloudSyncBookkeeping)
    }

    override func tearDown() async throws {
        defer { ownedManager.release() }
        hostDefaults?.restore()
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func night() -> HRVSession {
        HRVSession(
            id: UUID(), startDate: Date(timeIntervalSince1970: 1_790_000_000), endDate: Date(timeIntervalSince1970: 1_790_028_800),
            state: .complete, sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
    }

    /// The live record a device holding `session` uploads, its payload
    /// sealed as the upload seals it, or `payload` in its place.
    private func liveRecord(of session: HRVSession, payload: Data? = nil) throws -> CKRecord {
        standInForConfirmedICloudAccount()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let sealed = try payload ?? CloudPayloadCodec.sealForUpload(DataCompression.compress(encoder.encode(session)))
        let file = directory.appendingPathComponent("\(session.id.uuidString).asset")
        try sealed.write(to: file)
        let record = CKRecord(recordType: "HRVSession", recordID: CKRecord.ID(recordName: session.id.uuidString, zoneID: zone))
        record["isDeleted"] = Int64(0) as CKRecordValue
        record["sessionData"] = CKAsset(fileURL: file)
        return record
    }

    /// Archives `session`, quarantined as the push leaves a copy it cannot
    /// read; with `unopenable`, its file is overwritten so no read opens it.
    private func holdQuarantined(
        _ session: HRVSession, unopenable: Bool, reason: QuarantineReason = .noKeyOpens
    ) throws -> URL {
        try archive.archive(session)
        let entry = try XCTUnwrap(archive.entryById(session.id))
        let file = archive.state.resolveFileURL(for: entry)
        if unopenable { try Data("sealed with a key this phone never had".utf8).write(to: file) }
        manager.state.markQuarantined(session.id, reason: reason)
        return file
    }

    /// A held file no read opens is replaced by an iCloud copy that opens,
    /// counted as refreshed, and leaves quarantine.
    func testAnUnopenableHeldCopyIsReplacedByAnICloudCopyThatOpens() async throws {
        let session = night()
        _ = try holdQuarantined(session, unopenable: true)
        XCTAssertThrowsError(try archive.retrieve(session.id))

        let outcome = await manager.pull.processRemoteRecord(try liveRecord(of: session), forgotten: [])

        XCTAssertEqual(outcome.refreshed, 1)
        XCTAssertEqual(try archive.retrieve(session.id)?.id, session.id)
        XCTAssertFalse(manager.state.quarantinedSessionIds.contains(session.id))
        XCTAssertTrue(manager.state.uploadedSessionIds.contains(session.id))
    }

    /// A held session file a newer build wrote is owned by that build, even
    /// while its index entry is current and the rest of it does not decode
    /// here: no iCloud copy replaces it.
    func testAHeldFileFromANewerBuildIsNeverReplaced() async throws {
        let session = night()
        let file = try holdQuarantined(session, unopenable: false)
        let newer = "{\"schemaVersion\": \(HRVSession.currentSchemaVersion + 1), \"id\": \"written by a newer build\"}"
        try Data(newer.utf8).write(to: file)
        XCTAssertThrowsError(try archive.retrieve(session.id))
        XCTAssertTrue(manager.pull.isFromNewerBuild(session.id))

        let outcome = await manager.pull.processRemoteRecord(try liveRecord(of: session), forgotten: [])

        XCTAssertEqual(outcome.refreshed, 0)
        XCTAssertEqual(try Data(contentsOf: file), Data(newer.utf8), "the newer build's file is untouched")
        XCTAssertTrue(manager.state.quarantinedSessionIds.contains(session.id))
    }

    /// A held file with this build's schema that does not open is not a
    /// newer build's.
    func testAnUnopenableFileOfThisSchemaIsNotANewerBuilds() throws {
        let session = night()
        let file = try holdQuarantined(session, unopenable: false)
        try Data("{\"schemaVersion\": \(HRVSession.currentSchemaVersion), \"id\": 1}".utf8).write(to: file)
        XCTAssertFalse(manager.pull.isFromNewerBuild(session.id))
    }

    /// A held file is left byte for byte as it was when the iCloud copy does
    /// not open either, and it stays quarantined.
    func testAnICloudCopyThatDoesNotOpenLeavesTheHeldFileAsItIs() async throws {
        let session = night()
        let file = try holdQuarantined(session, unopenable: true)
        let before = try Data(contentsOf: file)
        let sealedElsewhere = try XCTUnwrap(AES.GCM.seal(Data("other".utf8), using: SymmetricKey(size: .bits256)).combined)
        let foreign = CloudPayloadCodec.magic + Data([CloudPayloadCodec.version]) + sealedElsewhere

        let outcome = await manager.pull.processRemoteRecord(try liveRecord(of: session, payload: foreign), forgotten: [])

        XCTAssertEqual(outcome.refreshed, 0)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertTrue(manager.state.quarantinedSessionIds.contains(session.id))
    }

    /// A quarantined session whose held copy opens is not written over; it
    /// leaves quarantine so it uploads as usual.
    func testAHeldCopyThatOpensIsKeptAndLeavesQuarantine() async throws {
        var session = night()
        let file = try holdQuarantined(session, unopenable: false)
        let before = try Data(contentsOf: file)
        session.notes = "the iCloud copy"

        let outcome = await manager.pull.processRemoteRecord(try liveRecord(of: session), forgotten: [])

        XCTAssertEqual(outcome.refreshed, 0)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(manager.state.quarantinedSessionIds.contains(session.id))
    }

    /// An undecodable held file replaced by an iCloud copy that opens is kept,
    /// byte for byte, in `QuarantinedDuplicates/`.
    func testAReplacedHeldFileIsKeptInQuarantinedDuplicates() async throws {
        let session = night()
        let file = try holdQuarantined(session, unopenable: true, reason: .undecodable)
        let before = try Data(contentsOf: file)

        let outcome = await manager.pull.processRemoteRecord(try liveRecord(of: session), forgotten: [])

        XCTAssertEqual(outcome.refreshed, 1)
        let parked = try XCTUnwrap(archive.store.parkedCopies(of: session.id))
        XCTAssertEqual(try parked.map { try Data(contentsOf: $0) }, [before])
    }

    /// A held file the phone refuses to read (data protection while locked)
    /// is left as it is, and the record is tried again at the next pull: the
    /// launch's one try is not spent on it.
    func testAHeldFileRefusedWhileLockedIsLeftAndTriedAgainLater() async throws {
        let session = night()
        let file = try holdQuarantined(session, unopenable: true)
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let record = try liveRecord(of: session)

        let locked = await manager.pull.processRemoteRecord(record, forgotten: [])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        XCTAssertEqual(locked.refreshed, 0)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertTrue(manager.state.quarantinedSessionIds.contains(session.id))
        XCTAssertTrue(CloudPullCoordinator.notTriedThisLaunch(session.id, version: record.recordChangeTag))
    }

    /// A quarantine written before reasons were kept loads with every id
    /// read as `.unknown`.
    func testALegacyQuarantineLoadsWithUnknownReasons() throws {
        let id = UUID()
        let stateDirectory = directory.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode([id.uuidString]).write(to: stateDirectory.appendingPathComponent("quarantined_uploads.json"))
        var state = CloudKitSyncState(syncStateURL: stateDirectory.appendingPathComponent("sync_state.json"))

        state.loadAll()

        XCTAssertTrue(state.quarantinedSessionIds.contains(id))
        XCTAssertEqual(state.quarantineReason(of: id), .unknown)
    }

    /// Only AES-GCM refusing every key reads as "no key opens it"; a
    /// keychain that refuses the read (a locked device) does not.
    func testOnlyAnAuthenticationFailureReadsAsNoKeyOpens() throws {
        let sealedElsewhere = try EncryptionManager(keyStore: Self.oneKey()).encrypt(Data("night".utf8))
        XCTAssertThrowsError(try EncryptionManager(keyStore: Self.oneKey()).decrypt(sealedElsewhere)) { error in
            XCTAssertTrue(CloudKitSyncManager.noKeyOpens(error))
        }
        XCTAssertFalse(CloudKitSyncManager.noKeyOpens(EncryptionManager.EncryptionError.keychainError(errSecInteractionNotAllowed)))
        XCTAssertFalse(CloudKitSyncManager.noKeyOpens(SessionArchive.ArchiveError.fileNotFound))
    }

    /// A key store holding one key of its own.
    private static func oneKey() -> EncryptionManager.KeyStore {
        let held = EncryptionManager.StoredKey(account: EncryptionManager.legacyAccount, key: SymmetricKey(size: .bits256))
        return EncryptionManager.KeyStore(read: { [held] }, add: { held })
    }
}
