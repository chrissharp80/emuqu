// A save that lost a revision race: which copy goes over the server's, and the
// re-save with this device's fields on the server record.

import CloudKit
import CryptoKit
import Foundation

extension CloudKitSyncManager {
    /// Re-save a record that lost a revision race.
    ///
    /// `.serverRecordChanged` must not simply call
    /// `markUploaded`. That is wrong in the direction that loses data
    /// silently — CloudKit reports the conflict because the save did NOT
    /// happen, so the local state would say "uploaded" while the server kept the
    /// older contents. It mattered most where re-upload is the whole point:
    /// `forceReuploadSession` after a reanalysis, and the sanitation queue,
    /// both of which clear the uploaded marker precisely to overwrite an
    /// existing record.
    ///
    /// The error carries the server's record. Re-applying this device's fields
    /// onto it preserves the change tag, which is what lets the save succeed.
    /// Last writer wins, by edit time (`CloudKitSessionFreshness`): a server
    /// copy edited more recently on another device is not overwritten — the
    /// session counts as uploaded, and the pull imports the newer copy.
    ///
    /// The one exception is a deletion. A server record flagged deleted means
    /// the user removed the session on another device; copying this device's
    /// `isDeleted = 0` over it would bring the session back everywhere. The
    /// deletion wins and is applied here, the same way a pull applies it. A
    /// record marked kept on another device (`keptOnDeviceMarker`) is not
    /// overwritten either: the session counts as uploaded and the record stays
    /// a marker, as the pull leaves it.
    ///
    /// Shared by the batch push and the direct upload
    /// (`CloudKitSyncManager.resolveDirectConflict`), which persists the state
    /// afterwards. Always returns false: a conflict never stops the cycle. A
    /// re-save that returns after the stall watchdog fired marks nothing, as
    /// in `pushOne`. The server copy's edit stamp counts as seen
    /// (`CloudKitSessionFreshness.noteSeen`).
    func resolveConflict(
        _ error: CKError, prepared: PreparedUpload, sessionId: UUID
    ) async -> Bool {
        guard let serverRecord = error.serverRecord else {
            noteConflictUnresolved(sessionId, reason: "no server record in the error")
            return false
        }
        CloudKitSessionFreshness.noteSeen(CloudKitSessionFreshness.modifiedAt(of: serverRecord))
        let serverFlag = serverRecord["isDeleted"] as? Int64 ?? 0
        if serverFlag == 1, !trashRestore.isRestored(sessionId) {
            pull.applyDeletionMetDuringUpload(sessionId, deletedAt: serverRecord.modificationDate)
            return false
        }
        guard overwrites(serverRecord, with: prepared, sessionId: sessionId) else { return false }
        trashRestore.markIfReplacingTombstone(serverRecord, sessionId: sessionId)
        await saveResolved(serverRecord, sessionId: sessionId)
        return false
    }

    /// Whether this device's copy goes over `serverRecord`. Kept on another
    /// device, or yielding to a newer copy, ends the upload as done, so a
    /// Trash restore's flag goes with it: left set, this device would ignore
    /// every later deletion of the session.
    private func overwrites(_ serverRecord: CKRecord, with prepared: PreparedUpload, sessionId: UUID) -> Bool {
        let keptOnDevice = (serverRecord["isDeleted"] as? Int64) == Self.keptOnDeviceMarker
        if keptOnDevice { state.markUploaded(sessionId) }
        guard !keptOnDevice, CloudKitSessionFreshness.overwrite(
            serverRecord, with: prepared.record, restoring: trashRestore.isRestored(sessionId),
            fields: optionalFields, yieldingIn: &state
        ) else {
            trashRestore.clear(sessionId)
            return false
        }
        return true
    }

    /// Save the server record with this device's fields on it. One that
    /// returns after the stall watchdog fired, or once the account is no
    /// longer confirmed, marks nothing.
    private func saveResolved(_ serverRecord: CKRecord, sessionId: UUID) async {
        do {
            let saved = try await saveUpload(serverRecord)
            guard !Task.isCancelled, isAccountConfirmed else { return }
            state.markUploaded(sessionId)
            state.noteRecordVersion(saved.recordChangeTag, of: sessionId)
            trashRestore.clear(sessionId)
        } catch is CloudUploadStopped {
            return
        } catch {
            noteConflictUnresolved(sessionId, reason: "\(error)")
        }
    }

    /// Leave the session pending after a conflict we could not resolve.
    ///
    /// Marked failed, never uploaded — the whole point of F2 is that a conflict
    /// is not a successful save. The backoff spaces the next attempt out rather
    /// than spinning against a device that is writing concurrently.
    private func noteConflictUnresolved(_ sessionId: UUID, reason: String) {
        state.markFailed(sessionId)
        debugLog("[CloudKit] Conflict unresolved for \(sessionId.uuidString.prefix(8)): \(reason)",
                 level: .error)
    }
}
