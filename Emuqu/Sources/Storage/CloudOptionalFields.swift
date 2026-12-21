import CloudKit
import Foundation
import os

/// The plain session-record fields a build adds before they are deployed to
/// the production CloudKit schema: the edit time
/// (`CloudKitSessionFreshness.modifiedAtField`) and the restore time
/// (`TrashRestoreCoordinator.restoredAtField`).
///
/// A save the server refuses (`CloudSchemaFault.refusedSave`) that carried
/// one of them is sent once more without them. If that one goes through, the
/// schema may lack them; once that has happened `refusalsThatDropTheFields`
/// times, so one transient refusal that passed on the retry does not count,
/// they are left off every save for the rest of the launch and the miss is
/// logged as an error. Edits and restores then reach
/// other devices only through the encrypted payload and the record's
/// modification date. A relaunch tries them again, so deploying the schema
/// needs no app change. A save refused again without them is refused for
/// another reason, and that error is the caller's.
///
/// One per `CloudKitSyncManager` (`optionalFields`), which hands it to the
/// code that stamps the fields; the app's manager holds the launch's.
final class CloudOptionalFields: Sendable {
    static let all: [CKRecord.FieldKey] = [
        CloudKitSessionFreshness.modifiedAtField,
        TrashRestoreCoordinator.restoredAtField
    ]

    /// Saves refused with the fields that then went through without them,
    /// before the fields are left off. No Apple figure: two, so a single
    /// transient refusal cannot drop them for the launch.
    static let refusalsThatDropTheFields = 2

    /// Saves this launch refused with the fields and took without them.
    private let refusals = OSAllocatedUnfairLock(initialState: 0)

    /// Whether this launch found the production schema without the fields.
    var areRejected: Bool { refusals.withLock { $0 >= Self.refusalsThatDropTheFields } }

    /// Writes `date` to the optional field `key` of `record`, unless this
    /// launch found the schema without the fields.
    func set(_ date: Date, for key: CKRecord.FieldKey, on record: CKRecord) {
        guard !areRejected else { return }
        record[key] = date as CKRecordValue
    }

    /// Saves `record` through `send`. A refused save of a record carrying an
    /// optional field is sent once more without them (`withoutOptionalFields`);
    /// `record` itself is not changed.
    @MainActor
    func save(
        _ record: CKRecord,
        through send: @MainActor (CKRecord) async throws -> CKRecord
    ) async throws -> CKRecord {
        do {
            return try await send(record)
        } catch where CloudSchemaFault.of(error, during: .save) == .refusedSave {
            guard let plain = Self.withoutOptionalFields(record) else { throw error }
            let saved = try await send(plain)
            noteRefused()
            return saved
        }
    }

    /// A copy of `record` without the optional fields; nil when it carries
    /// none, so there is nothing to retry without.
    static func withoutOptionalFields(_ record: CKRecord) -> CKRecord? {
        guard all.contains(where: { record[$0] != nil }), let copy = record.copy() as? CKRecord else { return nil }
        for key in all { copy[key] = nil }
        return copy
    }

    /// The save went through without the fields: counted, and at
    /// `refusalsThatDropTheFields` they are left off from now on.
    private func noteRefused() {
        let count = refusals.withLock { count in
            count += 1
            return count
        }
        guard count == Self.refusalsThatDropTheFields else { return }
        debugLog(
            "[CloudKit] The production schema lacks \(Self.all.joined(separator: ", ")); saves go without them this launch, and edits and restores reach other devices only through the payload until it is deployed",
            level: .error
        )
    }
}
