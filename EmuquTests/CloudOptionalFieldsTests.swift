import CloudKit
@testable import Emuqu
import XCTest

/// A save the production schema refuses for the fields a newer build adds
/// goes through once more without them, and they stay off for the launch.
@MainActor
final class CloudOptionalFieldsTests: XCTestCase {
    /// A stand-in for the database: records every save and refuses those
    /// `refuses` names.
    private final class RefusingDatabase {
        var sent: [CKRecord] = []
        let refuses: (CKRecord) -> CKError.Code?

        init(refuses: @escaping (CKRecord) -> CKError.Code?) { self.refuses = refuses }

        func save(_ record: CKRecord) throws -> CKRecord {
            sent.append(record)
            if let code = refuses(record) { throw CKError(code) }
            return record
        }
    }

    private let modifiedAt = CloudKitSessionFreshness.modifiedAtField
    private let restoredAt = TrashRestoreCoordinator.restoredAtField

    /// The error `work` threw, or nil when it returned.
    private func failure(_ work: () async throws -> CKRecord) async -> Error? {
        do {
            _ = try await work()
            return nil
        } catch {
            return error
        }
    }

    private func sessionRecord(stamped: Bool) -> CKRecord {
        let record = CKRecord(recordType: "HRVSession", recordID: CKRecord.ID(recordName: UUID().uuidString))
        record["isDeleted"] = 0 as CKRecordValue
        if stamped {
            record[modifiedAt] = Date(timeIntervalSince1970: 1_790_000_000) as CKRecordValue
            record[restoredAt] = Date(timeIntervalSince1970: 1_789_000_000) as CKRecordValue
        }
        return record
    }

    /// The schema lacks the edit time: the save goes up without the optional
    /// fields and the caller's record is untouched. One such refusal may be
    /// transient and keeps the fields; the second leaves later stamps off.
    func testASaveRefusedForAnOptionalFieldGoesUpWithoutIt() async throws {
        let fields = CloudOptionalFields()
        let modifiedAt = self.modifiedAt
        let database = RefusingDatabase { $0[modifiedAt] != nil ? .serverRejectedRequest : nil }
        let record = sessionRecord(stamped: true)

        let saved = try await fields.save(record) { try database.save($0) }

        XCTAssertEqual(database.sent.count, 2)
        XCTAssertNil(saved[modifiedAt])
        XCTAssertNil(saved[restoredAt])
        XCTAssertEqual(saved["isDeleted"] as? Int64, 0)
        XCTAssertNotNil(record[modifiedAt], "the caller's record was changed")
        XCTAssertFalse(fields.areRejected, "one refusal that passed on the retry dropped the fields")
        _ = try await fields.save(sessionRecord(stamped: true)) { try database.save($0) }
        XCTAssertTrue(fields.areRejected)
        let later = sessionRecord(stamped: false)
        fields.set(Date(), for: modifiedAt, on: later)
        XCTAssertNil(later[modifiedAt])
    }

    /// A refused record carrying no optional field has nothing to retry
    /// without: one save, the server's error, nothing noted.
    func testARefusedRecordWithoutOptionalFieldsIsNotRetried() async {
        let fields = CloudOptionalFields()
        let database = RefusingDatabase { _ in .serverRejectedRequest }

        let error = await failure { try await fields.save(sessionRecord(stamped: false)) { try database.save($0) } }
        XCTAssertNotNil(error)

        XCTAssertEqual(database.sent.count, 1)
        XCTAssertFalse(fields.areRejected)
    }

    /// Refused again without the fields, the refusal was the record's own:
    /// the error is the caller's and later saves keep the fields.
    func testASaveRefusedWithAndWithoutTheFieldsKeepsThem() async {
        let fields = CloudOptionalFields()
        let database = RefusingDatabase { _ in .invalidArguments }

        let error = await failure { try await fields.save(sessionRecord(stamped: true)) { try database.save($0) } }
        XCTAssertNotNil(error)

        XCTAssertEqual(database.sent.count, 2)
        XCTAssertFalse(fields.areRejected)
        let later = sessionRecord(stamped: false)
        fields.set(Date(), for: modifiedAt, on: later)
        XCTAssertNotNil(later[modifiedAt])
    }

    /// A failure that is not a refusal is not sent again here; the push's
    /// own retry handles it.
    func testAPassingFailureIsNotResent() async {
        let fields = CloudOptionalFields()
        let database = RefusingDatabase { _ in .networkFailure }

        let error = await failure { try await fields.save(sessionRecord(stamped: true)) { try database.save($0) } }
        XCTAssertNotNil(error)

        XCTAssertEqual(database.sent.count, 1)
        XCTAssertFalse(fields.areRejected)
    }
}
