// Applying a deletion made on another device: removing the local copy,
// or keeping it in the Trash when it holds a change iCloud lacks.

import CloudKit
import Foundation

extension CloudPullCoordinator {
    /// Deleted on another device. Copying this device's `isDeleted = 0` over
    /// the tombstone brought the session back everywhere, so on a conflict
    /// with a tombstone — batch push or direct upload — the deletion wins and
    /// is applied here, the same way a pull applies it.
    func applyDeletionMetDuringUpload(_ sessionId: UUID, deletedAt: Date?) {
        let counts = handleDeletedRecord(sessionId: sessionId, sessionIdString: sessionId.uuidString, deletedAt: deletedAt)
        if counts.deleted > 0 { manager.pullVersion += 1 }
        debugLog("[CloudKit] Upload of \(sessionId.uuidString.prefix(8)) met a deletion from another device — applying it")
    }

    /// Handle a soft-deleted remote record by deleting the local copy if it exists
    /// (`removeLocalCopy`). `deletedAt` is when the tombstone was written to
    /// iCloud (its record's modification date), kept as the deletion's time
    /// here: dated by when this device applied it, the deletion read as newer
    /// than a Trash restore made since on the deleting device, and the next
    /// sync rewrote the tombstone over that restore.
    ///
    /// A local copy that could not be removed stays in the archive, and in
    /// the sync state: the deletion is not counted, the sync ends as an error
    /// rather than "Up to date", and the next pull, which lists the tombstone
    /// again, tries once more.
    func handleDeletedRecord(sessionId: UUID, sessionIdString: String, deletedAt: Date?) -> (new: Int, deleted: Int) {
        var deletedCount = 0
        if manager.archive.store.exists(sessionId) {
            do {
                try removeLocalCopy(sessionId, deletedAt: deletedAt)
                deletedCount = 1
            } catch {
                debugLog("[CloudKit] Pull: Failed to delete local session \(sessionIdString.prefix(8)): \(error)", level: .warning)
                manager.lastPullErrorMessage = String(
                    localized: "A session deleted on another device couldn't be removed from this device. It will be tried again at the next sync.",
                    bundle: LanguageManager.appBundle
                )
                return (0, 0)
            }
        }
        manager.state.markDeleted(sessionId)
        return (0, deletedCount)
    }

    /// The local copy of a session deleted on another device. It is normally
    /// not kept in this device's Trash: the deletion was made, and can be
    /// undone or made final, on the other device, and kept here a session
    /// deleted for good there could be restored here. So the file is removed
    /// directly (`deleteWithoutTrash`), which throws when the file will
    /// neither go nor move into the Trash, keeping the session.
    ///
    /// A copy with a change of this device's that iCloud does not hold yet
    /// (`hasUnsentLocalChange`) goes to this device's Trash instead, so the
    /// change is not lost unrecoverably. When the Trash cannot take it the
    /// copy stays, and the next pull tries again: it is never removed
    /// without a Trash copy.
    private func removeLocalCopy(_ sessionId: UUID, deletedAt: Date?) throws {
        if hasUnsentLocalChange(sessionId, deletedAt: deletedAt) {
            try manager.archive.delete(sessionId, deletedAt: deletedAt)
            return
        }
        try manager.archive.deleteWithoutTrash(sessionId, deletedAt: deletedAt)
        if !manager.archive.store.discardTrashed(sessionId) {
            debugLog("[CloudKit] Pull: \(sessionId.uuidString.prefix(8)) left a copy in the Trash, removed when the Trash expires", level: .warning)
        }
    }

    /// Whether this device changed the session in a way iCloud does not hold
    /// yet: an upload queued in the sync state (`pendingUploadIds`), a
    /// re-upload request on disk that sync has not taken in yet
    /// (`ReuploadRequestJournal`: an edit made while a long sync held the
    /// serializer), or a copy stamped as changed after the deletion was
    /// written to iCloud (`modifiedAt`).
    func hasUnsentLocalChange(_ sessionId: UUID, deletedAt: Date?) -> Bool {
        if manager.state.pendingUploadIds.contains(sessionId) { return true }
        if manager.archive.state.reuploadRequests.pending[sessionId] != nil { return true }
        guard let deletedAt, let modifiedAt = manager.archive.entryById(sessionId)?.modifiedAt else { return false }
        return modifiedAt > deletedAt
    }
}
