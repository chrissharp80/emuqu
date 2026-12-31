// The CKRecord a session goes up as: built off the main actor from the session with
// its Apple Health readings stripped, compressed and sealed by CloudPayloadCodec,
// carried in a temporary CKAsset file removed after the save.

import CloudKit
import CryptoKit
import Foundation

extension CloudKitSyncManager {
    /// Bundle of everything needed to call `privateDB.save(record)`.
    struct PreparedUpload: Sendable {
        let record: CKRecord
    }

    /// Move the expensive part of upload prep off the main actor.
    /// Returns nil only when the session cannot be retrieved (e.g., deleted
    /// between scheduling and execution). Throws on encode/encrypt errors.
    func prepareUploadOffMain(sessionId: UUID) async throws -> PreparedUpload? {
        let archive = self.archive
        let zoneID = self.zoneID
        let recordTypeName = self.recordType
        let fields = self.optionalFields
        return try await Task.detached(priority: .utility) { () -> PreparedUpload? in
            guard let session = try archive.retrieve(sessionId) else { return nil }
            let record = try Self.buildSessionRecord(
                from: session, zoneID: zoneID, recordTypeName: recordTypeName, fields: fields
            )
            return PreparedUpload(record: record)
        }.value
    }

    // `buildSessionRecord` is the single source of truth for the CK payload.
    // A second builder is how records ship without the Guideline 5.1.3
    // HealthKit strip (`CloudSessionPayload`); don't add one.

    /// Off-main version of `createRecord(from:)`. Pure compute + temp file
    /// write, no actor-isolated state read. Marked `nonisolated` so it
    /// can run from a detached task without main-actor hops.
    ///
    /// Throws `CloudUploadExclusion` for a session read out of Apple Health
    /// whole, or a sample night: this is the one builder every upload goes
    /// through, so the refusal here covers every path. Which figures worked
    /// out from the user's profile rest on Apple Health is what the workout
    /// recorded when it worked them out
    /// (`CloudSessionPayload.ProfileFromAppleHealth(recordedOn:)`). The edit
    /// stamp goes in through the launch's `fields` (`CloudOptionalFields`).
    nonisolated static func buildSessionRecord(
        from session: HRVSession, zoneID: CKRecordZone.ID, recordTypeName: String, fields: CloudOptionalFields
    ) throws -> CKRecord {
        guard !CloudSessionPayload.isHealthKitSourced(session) else { throw CloudUploadExclusion.healthKitSourced }
        guard !DemoSessionSeeder.isSampleData(session.tags) else { throw CloudUploadExclusion.sampleData }
        let recordID = CKRecord.ID(recordName: session.id.uuidString, zoneID: zoneID)
        let record = CKRecord(recordType: recordTypeName, recordID: recordID)
        record["sessionId"] = session.id.uuidString as CKRecordValue
        record["startDate"] = session.startDate as CKRecordValue
        record["isDeleted"] = 0 as CKRecordValue
        CloudKitSessionFreshness.stampRecord(record, from: session, fields: fields)
        // `recoveryScore`, `meanRMSSD` and `sessionType` are deliberately NOT
        // written as plaintext CKRecord fields. Nothing reads them back — the
        // pull path re-derives them from the payload — so they would be health information
        // published to iCloud for no functional gain.
        record["sessionData"] = try sessionAsset(for: session)
        return record
    }

    /// The session's payload as a record carries it: without its Apple
    /// Health and motion readings, compressed and encrypted, in a protected
    /// temp file that `cleanupTempAsset` removes after the save.
    nonisolated static func sessionAsset(for session: HRVSession) throws -> CKAsset {
        CKAsset(fileURL: try writeAssetFile(try compressedPayload(for: session), sessionId: session.id))
    }

    /// What the (encrypted) session payload contains: the session without
    /// anything read from Apple Health or the motion sensor, without the
    /// figures worked out from a profile value Apple Health filled in, and
    /// without the auto-window comparison (`CloudSessionPayload.uploadable`
    /// lists what stays behind).
    ///
    /// What does go up is still health data — the strap's `rrSeries`, the
    /// app's analysis and scores (`analysisResult`, `recoveryScore`,
    /// `frozenReadiness`, `hrvDataQuality`, the score breakdown's sub-scores),
    /// the app's training-load figures, a workout's GPS track and per-second
    /// samples, `tags`, `notes` and the morning feeling. What keeps it out of
    /// reach is the encryption in `CloudPayloadCodec.sealForUpload`, not this
    /// function.
    nonisolated private static func compressedPayload(for session: HRVSession) throws -> Data {
        let sanitized = CloudSessionPayload.uploadable(session)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        let compressed = try DataCompression.compress(try encoder.encode(sanitized))
        return try CloudPayloadCodec.sealForUpload(compressed)
    }

    /// The CKAsset temp file, deleted right after the save
    /// (`cleanupTempAsset`). Its bytes are already sealed
    /// (`compressedPayload`). The class is until-first-unlock, not complete:
    /// a sync running in the background while the device is locked must
    /// still be able to read the file to upload it.
    nonisolated private static func writeAssetFile(_ compressedData: Data, sessionId: UUID) throws -> URL {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ck_\(sessionId.uuidString)_\(UUID().uuidString.prefix(8))")
            .appendingPathExtension("gz")
        try compressedData.write(to: tempURL, options: [.completeFileProtectionUntilFirstUserAuthentication])
        return tempURL
    }

    /// Remove the temp file backing a CKAsset after the record has been saved.
    func cleanupTempAsset(for record: CKRecord) {
        guard let asset = record["sessionData"] as? CKAsset,
              let url = asset.fileURL else { return }
        removeTempFileIfNeeded(at: url, context: "session asset cleanup")
    }

    func removeTempFileIfNeeded(at url: URL, context: String) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain &&
                                            nsError.code == NSFileNoSuchFileError {
            // swallow-ok: the file is already gone
        } catch {
            debugLog("[CloudKit] Failed \(context): \(error)")
        }
    }
}
