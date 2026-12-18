import CloudKit
import CryptoKit
@testable import Emuqu
import XCTest

/// A session this device holds but cannot open, quarantined by the push,
/// and its iCloud copy (`CloudPullCoordinator.restoreUnopenableCopy`), on a
/// sync manager of the test's own over a temporary archive.
///
/// The iCloud copy replaces the held file only when the held file cannot be
/// opened and the iCloud copy can: a held copy that opens is never written
/// over, and a held file is never changed when the iCloud copy does not
/// open either.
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
    private func holdQuarantined(_ session: HRVSession, unopenable: Bool) throws -> URL {
        try archive.archive(session)
        let entry = try XCTUnwrap(archive.entryById(session.id))
        let file = archive.state.resolveFileURL(for: entry)
        if unopenable { try Data("sealed with a key this phone never had".utf8).write(to: file) }
        manager.state.markQuarantined(session.id)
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
