import CloudKit
@testable import Emuqu
import XCTest

/// A CloudKit refusal is judged by its code and the request that drew it,
/// never by the server's message.
final class CloudSchemaFaultTests: XCTestCase {
    private func ckError(_ code: CKError.Code, message: String = "") -> CKError {
        CKError(_nsError: NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: [NSLocalizedDescriptionKey: message]))
    }

    private func partialFailure(_ inner: [CKError]) -> CKError {
        let zone = CKRecordZone.ID(zoneName: "z", ownerName: CKCurrentUserDefaultName)
        let byItem = Dictionary(uniqueKeysWithValues: inner.enumerated().map { index, error in
            (CKRecord.ID(recordName: "item-\(index)", zoneID: zone), error)
        })
        return CKError(_nsError: NSError(domain: CKErrorDomain, code: CKError.Code.partialFailure.rawValue, userInfo: [
            CKPartialErrorsByItemIDKey: byItem
        ]))
    }

    /// The sync's own query cannot fail with these except for a missing
    /// record type or index; a fetch by ID with `unknownItem` is only a
    /// record that is not there.
    func testAQueryRefusedForAMissingTypeOrIndexIsTheContainersSchema() {
        XCTAssertEqual(CloudSchemaFault.of(ckError(.unknownItem), during: .query), .containerSchema)
        XCTAssertEqual(CloudSchemaFault.of(ckError(.invalidArguments), during: .query), .containerSchema)
        XCTAssertEqual(CloudSchemaFault.of(ckError(.unknownItem), during: .fetch), .none)
        XCTAssertEqual(CloudSchemaFault.of(ckError(.unknownItem), during: .save), .none)
    }

    /// A save the server rejects, or finds invalid, is a refused save; a
    /// passing failure is not.
    func testASaveTheServerRejectsIsARefusedSave() {
        XCTAssertEqual(CloudSchemaFault.of(ckError(.serverRejectedRequest), during: .save), .refusedSave)
        XCTAssertEqual(CloudSchemaFault.of(ckError(.invalidArguments), during: .save), .refusedSave)
        XCTAssertEqual(CloudSchemaFault.of(ckError(.networkFailure), during: .save), .none)
        XCTAssertEqual(CloudSchemaFault.of(ckError(.serverRejectedRequest), during: .query), .none)
    }

    /// A partial failure is judged by its items, past the
    /// `batchRequestFailed` CloudKit gives every other item of the batch.
    func testAPartialFailureIsJudgedByItsItems() {
        let batch = partialFailure([ckError(.batchRequestFailed), ckError(.invalidArguments)])
        XCTAssertEqual(CloudSchemaFault.of(batch, during: .query), .containerSchema)
        XCTAssertEqual(CloudSchemaFault.of(batch, during: .fetch), .none)
        XCTAssertEqual(CloudSchemaFault.of(partialFailure([ckError(.batchRequestFailed)]), during: .query), .none)
    }

    /// The message is not read: an English schema message on a passing code
    /// is nothing, and a refusal in another language is still a refusal.
    func testTheServersMessageDecidesNothing() {
        let english = ckError(.networkFailure, message: "Cannot create new type HRVSession in production schema")
        XCTAssertEqual(CloudSchemaFault.of(english, during: .save), .none)
        let german = ckError(.serverRejectedRequest, message: "Die Anfrage wurde vom Server abgelehnt")
        XCTAssertEqual(CloudSchemaFault.of(german, during: .save), .refusedSave)
        let plain = NSError(domain: NSURLErrorDomain, code: -1, userInfo: [NSLocalizedDescriptionKey: "Did not find record type: HRVSession"])
        XCTAssertEqual(CloudSchemaFault.of(plain, during: .query), .none)
    }
}
