// One remote record into the local archive: fetching its backup file,
// decoding it off the main actor, and importing or skipping the session.

import CloudKit
import Foundation

extension CloudPullCoordinator {
    /// Process a single remote CloudKit record: handle soft-deletes, archive
    /// new sessions, and replace a held copy only with a newer one. A session
    /// deleted forever on this device (in `forgotten`) is left alone, whatever
    /// iCloud holds of it: never imported, refreshed or marked uploaded.
    /// Cheap guards run on the main actor; the expensive asset read + decompress +
    /// JSON decode runs in a detached utility task (see comment at the decode site).
    ///
    /// `backfillId` reports the session id when this record was
    /// archived as a NEW session, so `pullRemoteChanges` can hand it to the
    /// HK sleep/vitals backfill (synced past sessions arrive with the
    /// HK-derived snapshots stripped per Guideline 5.1.3 and must be
    /// re-derived locally). nil for skips and deletes.
    ///
    /// A record marked kept on another device
    /// (`CloudKitSyncManager.keptOnDeviceMarker`) has no payload and is left
    /// alone; a copy held here counts as uploaded and stays as it is. A
    /// restore made on another device after this one applied a deletion
    /// (`isRestoreToAdopt`) is imported with this pull; the local deletion is
    /// dropped only in the step that writes the iCloud copy here.
    func processRemoteRecord(_ record: CKRecord, forgotten: Set<UUID>) async -> RecordOutcome {
        let sessionIdString = record.recordID.recordName
        guard let sessionId = UUID(uuidString: sessionIdString), !forgotten.contains(sessionId) else { return RecordOutcome() }
        let deletedFlag = record["isDeleted"] as? Int64 ?? 0
        // Handle soft-deleted records — except one this device restored from
        // the Trash and has not uploaded yet: its upload overrides the
        // tombstone, and deleting it here undid the restore.
        if deletedFlag == 1, !manager.trashRestore.isRestored(sessionId) {
            let counts = handleDeletedRecord(sessionId: sessionId, sessionIdString: sessionIdString, deletedAt: record.modificationDate)
            return RecordOutcome(new: counts.new, deleted: counts.deleted)
        }
        if deletedFlag == CloudKitSyncManager.keptOnDeviceMarker {
            _ = isKnownLocally(sessionId, listed: record)
            return RecordOutcome()
        }
        let adopting = isRestoreToAdopt(record, sessionId: sessionId)
        guard adopting || !isKnownLocally(sessionId, listed: record) else { return await refreshIfRemoteIsNewer(record, sessionId: sessionId) }
        guard let fetched = await assetFile(for: record) else { return RecordOutcome() }
        return await importPulledSession(from: fetched, sessionId: sessionId, sessionIdString: sessionIdString, adoptingRestore: adopting)
    }

    /// The local file of the record's backup and the record it came from,
    /// fetching the full record when the listing left it out; nil when there
    /// is none. The file's date and change tag are the fetched record's: the
    /// record may have been edited on another device since it was listed. A live record that
    /// carries no backup is kept as the pull's error, as a failed fetch is
    /// (`recordWithAsset`): the session is not imported, so the sync must not
    /// read "Up to date".
    func assetFile(for record: CKRecord) async -> (url: URL, record: CKRecord)? {
        guard let full = await recordWithAsset(record) else { return nil }
        guard let asset = full["sessionData"] as? CKAsset, let assetURL = asset.fileURL else {
            debugLog("[CloudKit] Pull: No asset data for \(record.recordID.recordName.prefix(8))", level: .warning)
            manager.lastPullErrorMessage = String(
                localized: "A session in iCloud has no recording attached, so it couldn't be imported.",
                bundle: LanguageManager.appBundle
            )
            return nil
        }
        return (assetURL, full)
    }

    /// This device applied a deletion of the session (from another device,
    /// or its own), and another device has since restored it from its Trash:
    /// the record carries the restore marker, dated after the deletion here
    /// (`TrashRestoreCoordinator.restoreIsNewer`). This pull imports the
    /// session, rather than the daily re-check of local deletions doing it up
    /// to a day later. A session deleted forever here never reaches this point.
    private func isRestoreToAdopt(_ record: CKRecord, sessionId: UUID) -> Bool {
        !manager.archive.store.exists(sessionId) && manager.archive.store.wasIntentionallyDeleted(sessionId)
            && TrashRestoreCoordinator.restoreIsNewer(record, thanDeletionAt: manager.archive.store.deletionTime(of: sessionId))
    }

    /// The record with its backup file. A listed record carries only
    /// `listingKeys`, so the full one is fetched; nil, with the failure
    /// reported, when that fetch fails.
    private func recordWithAsset(_ record: CKRecord) async -> CKRecord? {
        if record["sessionData"] is CKAsset { return record }
        do {
            return try await manager.privateDB.record(for: record.recordID)
        } catch {
            // A pull the stall watchdog abandoned reports nothing into the next one.
            guard !Task.isCancelled else { return nil }
            manager.lastPullErrorMessage = manager.cloudKitErrorMessage(error)
            debugLog("[CloudKit] Pull: fetching \(record.recordID.recordName.prefix(8)) failed: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    /// True when this device already has the session, or deleted it on
    /// purpose (so a pull never re-downloads something the user removed). The
    /// session is then marked uploaded — unless it is pending: a pending id is
    /// a local change waiting to go up, and iCloud holding an older copy does
    /// not make it uploaded. Whether a held copy is replaced by a newer one is
    /// `refreshIfRemoteIsNewer`'s decision.
    private func isKnownLocally(_ sessionId: UUID, listed record: CKRecord) -> Bool {
        guard manager.archive.store.exists(sessionId) || manager.archive.store.wasIntentionallyDeleted(sessionId) else {
            return false
        }
        // A Trash restore not yet uploaded is not in iCloud, whatever the
        // queue says: its upload clears the flag.
        if !manager.state.pendingUploadIds.contains(sessionId), !manager.trashRestore.isRestored(sessionId) {
            markHeldCopy(sessionId, against: record)
        }
        return true
    }

    /// A held copy edited later than the iCloud copy (`holdsUnsentEdit`) is a
    /// change iCloud lacks whatever the bookkeeping says, such as one whose
    /// upload request was lost with the launch that made it: it is queued to
    /// go up rather than marked uploaded. Any other held copy is what iCloud
    /// holds, or older.
    private func markHeldCopy(_ sessionId: UUID, against record: CKRecord) {
        let local = manager.archive.entryById(sessionId)?.modifiedAt
        if CloudKitSessionFreshness.holdsUnsentEdit(localModifiedAt: local, remoteModifiedAt: CloudKitSessionFreshness.modifiedAt(of: record)) {
            manager.state.markRemoved(sessionId)
        } else {
            manager.state.markUploaded(sessionId)
        }
    }

    /// Asset read + decompress + JSON decode run off
    /// the main actor (a
    /// 30k-point rrSeries decode per record, repeated for every
    /// pulled record in one uninterrupted MainActor slice, would freeze
    /// launch/foreground). Only `assetURL` (URL, Sendable) crosses
    /// into the detached task; only the decoded `HRVSession`
    /// (Sendable value struct) crosses back.
    ///
    /// CloudKit-pulled sessions are the authoritative
    /// cross-device-merged version of their session id. Folding
    /// them into a local same-night entry is double-merging AND
    /// catastrophically slow under load (one pull can trigger dozens
    /// of merges in seconds — each one a full
    /// retrieve + decrypt + decode + merge + encode + encrypt +
    /// write + SHA256 + index save, all on main thread under
    /// archiveLock). The merge is skipped here; the existing
    /// `removeDuplicates` migration handles genuine stale-night
    /// cleanup after the 24-hour safety window.
    ///
    /// NOTE: `archive.archive` (encode + encrypt + write under archiveLock)
    /// runs on the main actor, bounded per record.
    ///
    /// Per-record failures are surfaced instead of only
    /// debug-logged. The record IS retried on the next pull (it stays
    /// un-marked, and the query returns everything), but a record that fails
    /// deterministically (corrupt asset, future-schema payload) would fail
    /// forever while Settings shows "Up to date". Recording it here makes the
    /// sync body report `.error` and skip the lastSyncDate stamp.
    ///
    /// A record sealed with a key this device does not hold yet — another
    /// device's, still travelling through iCloud Keychain — is not a failure:
    /// it stays un-imported and the next pull, once the key has arrived,
    /// imports it. Reporting it as an error would withhold the sync stamp and
    /// re-run the full pull on every activation until then. It is counted
    /// instead (`RecordOutcome.awaitingKey`), and the sync ends waiting for
    /// keys rather than up to date (`CloudKitSyncManager.completion`).
    ///
    /// A record saved by a newer app version is skipped the same way: this
    /// build refuses to write it, and an error would keep sync failing on
    /// every pull until the app is updated.
    ///
    /// A restore made on another device (`adoptingRestore`) drops the local
    /// deletion in the same step as the write
    /// (`SessionArchive.archiveRestoredFromAnotherDevice`), so a failed
    /// download, decode or write leaves the session deleted and in this
    /// device's Trash. A Trash copy left here is removed once the session is
    /// in the archive.
    private func importPulledSession(
        from fetched: (url: URL, record: CKRecord), sessionId: UUID, sessionIdString: String, adoptingRestore: Bool
    ) async -> RecordOutcome {
        let (assetURL, version) = (fetched.url, fetched.record.recordChangeTag)
        do {
            let session = try await Task.detached(priority: .utility) {
                try Self.decodeSessionAsset(at: assetURL, archiveKey: manager.archive.encryption)
            }.value
            // The stall watchdog fired, or the account changed, while it
            // decoded: the next sync imports it.
            guard !Task.isCancelled, manager.isAccountConfirmed else { return RecordOutcome() }
            if adoptingRestore {
                try manager.archive.archiveRestoredFromAnotherDevice(session)
            } else {
                try manager.archive.archive(session, skipSameNightMerge: true)
                manager.archive.store.discardTrashed(sessionId)
            }
            manager.state.markUploaded(sessionId)
            manager.state.noteRecordVersion(version, of: sessionId)
            return RecordOutcome(new: 1, backfillId: sessionId)
        } catch {
            return importFailure(error, sessionIdString: sessionIdString)
        }
    }

    /// A record that could not be imported: waiting for its key and from a
    /// newer app version are skipped quietly (see `importPulledSession`) and
    /// named as unread (`RecordOutcome.unreadId`); anything else is reported.
    func importFailure(_ error: Error, sessionIdString: String) -> RecordOutcome {
        let unread = UUID(uuidString: sessionIdString)
        if let codecError = error as? CloudPayloadCodec.CodecError, case .noMatchingKey = codecError {
            debugLogExternal("iCloud record \(sessionIdString.prefix(8)) is waiting for its backup key to sync to this device", cause: .iCloud)
            return RecordOutcome(awaitingKey: 1, unreadId: unread)
        } else if let archiveError = error as? SessionArchive.ArchiveError,
                  case .newerSchemaVersion(let version) = archiveError {
            debugLog("[CloudKit] Pull: \(sessionIdString.prefix(8)) is from a newer app version (schema v\(version)) — skipped until the app is updated", level: .warning)
            return RecordOutcome(unreadId: unread)
        } else if !Task.isCancelled {
            // A pull the stall watchdog abandoned reports nothing into the next one.
            manager.lastPullErrorMessage = String(localized: "A session from iCloud couldn't be imported: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
            debugLog("[CloudKit] Pull: Failed to process \(sessionIdString.prefix(8)): \(error.localizedDescription)", level: .warning)
        }
        return RecordOutcome()
    }

    /// JSONDecoder is not Sendable — a fresh one is built here, inside the
    /// detached closure, rather than captured across the actor boundary.
    nonisolated static func decodeSessionAsset(at assetURL: URL, archiveKey: EncryptionManager) throws -> HRVSession {
        let compressedData = try Data(contentsOf: assetURL)
        // Payloads are encrypted before upload. Older records predate
        // that and are still compressed-only, so decryption is attempted and
        // the raw bytes are used when it fails — otherwise every backup made
        // before encryption would be orphaned.
        // The codec identifies its own envelope, so a pre-encryption record is
        // recognised rather than inferred from a failed decryption: a
        // `try?`-and-fall-back would treat a
        // wrong-key ciphertext as legacy data and hand compressed garbage to
        // the decoder.
        let decrypted = try CloudPayloadCodec.decode(compressedData, archiveKey: archiveKey)
        let jsonData = try DataCompression.decompress(decrypted)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(HRVSession.self, from: jsonData)
    }
}
