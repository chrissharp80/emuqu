// Deleting a session: out of the index into the Trash with a tombstone, a deletion
// applied from another device, the deleted-id list, and when this device deleted
// each session (read by iCloud sync against a restore made elsewhere).

import CryptoKit
import Foundation
import os

extension ArchiveStore {
    /// Delete an archived session (moves to trash, tracks as intentionally deleted)
    ///
    /// Diagnostic: every delete leaves a breadcrumb
    /// in the log naming the session, its date, its type, and its
    /// recovery score. If a session goes missing from history,
    /// grepping the log for
    /// `[Archive] delete:` will say whether the deletion was a user
    /// action / migration / sync conflict and exactly when it ran.
    ///
    /// When the file cannot be moved to the Trash, the session goes back into
    /// the index and the error is thrown: the file is still in place, and the
    /// caller tells the user the delete did not happen. Returns false, having
    /// done nothing, for an id the archive does not hold.
    @discardableResult
    func delete(_ id: UUID, deletedAt: Date? = nil) throws -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard let entry = entryById(id) else {
            return false
        }
        let scoreStr = entry.recoveryScore.map { String(format: "%.1f", $0) } ?? "nil"
        debugLog("[Archive] delete: \(id.uuidString.prefix(8)) date=\(entry.date) type=\(entry.sessionType.rawValue) score=\(scoreStr)", level: .warning)
        try dropFromIndex(entry, deletedAt: deletedAt ?? Date())
        do {
            try moveToTrash(state.resolveFileURL(for: entry), id: id)
        } catch {
            debugLog("[Archive] ⚠️ Could not move session \(id.uuidString.prefix(8)) to the trash; keeping it: \(error)", level: .warning)
            undoDrop(entry)
            attempt("Archive.delete.restoreIndex") { try state.saveIndex() }
            throw error
        }
        return true
    }

    /// A deletion made on another device: out of the index with a tombstone,
    /// as `delete` does, but the file is removed rather than kept in the
    /// Trash, since that device holds the restore. A file that is already
    /// gone leaves the deletion in place, and one that will not go is moved
    /// into the Trash instead, where expiry (`discardTrashed`) removes it.
    /// One that will do neither stays where it is, so the session goes back
    /// into the index and the error is thrown, as `delete` does: left in the
    /// archive folder with nothing listing it, the health data would stay on
    /// the device while the deletion counted as done, and the orphan scan would
    /// adopt it back once its tombstone is forgotten. The caller retries.
    /// Returns false, having done nothing, for an id the archive does not hold.
    ///
    /// `deletedAt` is when the other device made the deletion, kept as its
    /// time here (nil: now): a Trash restore made there after it must still
    /// read as newer than this deletion (`TrashRestoreCoordinator.restoreIsNewer`).
    @discardableResult
    func deleteWithoutTrash(_ id: UUID, deletedAt: Date? = nil) throws -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard let entry = entryById(id) else { return false }
        debugLog("[Archive] delete (deleted on another device): \(id.uuidString.prefix(8)) date=\(entry.date) type=\(entry.sessionType.rawValue)", level: .warning)
        try dropFromIndex(entry, deletedAt: deletedAt ?? Date())
        let fileURL = state.resolveFileURL(for: entry)
        guard state.fileManager.fileExists(atPath: fileURL.path),
              attempt("Archive.deleteWithoutTrash.removeFile", { try state.fileManager.removeItem(at: fileURL) }) == nil
        else { return true }
        do {
            try moveToTrash(fileURL, id: id)
        } catch {
            debugLog("[Archive] ⚠️ Could not remove or move the file of \(id.uuidString.prefix(8)), deleted on another device; keeping it: \(error)", level: .warning)
            undoDrop(entry)
            attempt("Archive.deleteWithoutTrash.restoreIndex") { try state.saveIndex() }
            throw error
        }
        return true
    }

    /// Remove from the active index (in-memory) then persist both indexes,
    /// tombstone first: an index saved without its tombstone would let the
    /// next launch's orphan scan adopt the deleted session back. If either
    /// save fails, both in-memory changes and the deletion time are rolled
    /// back, and a tombstone already written is rewritten without the entry.
    ///
    /// `state.saveIndex()` nils the derived caches before persisting; drop them on
    /// the rollback path too so a stale state.sortedEntriesCache/state.sessionIdLookup
    /// can't keep serving (or hiding) the rolled-back entry.
    private func dropFromIndex(_ entry: SessionArchiveEntry, deletedAt: Date) throws {
        state.index.removeAll { $0.sessionId == entry.sessionId }
        state.deletedSessionIds.insert(entry.sessionId)
        state.stageDeletionTime(deletedAt, for: entry.sessionId)
        do {
            try state.saveDeletedIndex()
            try state.saveIndex()
        } catch {
            undoDrop(entry)
            throw error
        }
    }

    /// Put a dropped entry back in memory, untombstone it and rewrite the
    /// tombstone list without it. Saved before the index, so a failed index
    /// save leaves a file that is neither listed nor tombstoned, which the
    /// next launch's orphan scan adopts back.
    private func undoDrop(_ entry: SessionArchiveEntry) {
        state.index.append(entry)
        state.deletedSessionIds.remove(entry.sessionId)
        state.stageDeletionTime(nil, for: entry.sessionId)
        state.sortedEntriesCache = nil
        state.sessionIdLookup = nil
        attempt("Archive.delete.rollbackTombstone") { try state.saveDeletedIndex() }
    }

    /// Check if a session was intentionally deleted by the user
    func wasIntentionallyDeleted(_ id: UUID) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        return state.deletedSessionIds.contains(id)
    }

    /// Get all intentionally deleted session IDs
    var deletedIds: Set<UUID> {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        return state.deletedSessionIds
    }

    /// Remove a session from the deleted list: a trash restore, or a session
    /// deleted forever once its deletion no longer needs re-sending to iCloud
    /// (`SessionArchive.forgetDeletedSession`).
    ///
    /// A save that throws puts the mark and its time back, so memory and the
    /// file agree that the session is still deleted.
    func unmarkAsDeleted(_ id: UUID) throws {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        let deletedAt = deletionTime(of: id)
        let removed = state.deletedSessionIds.remove(id) != nil
        state.stageDeletionTime(nil, for: id)
        do {
            try state.saveDeletedIndex()
        } catch {
            if removed { putBackDeletionMark(id, deletedAt: deletedAt) }
            throw error
        }
    }

    /// The mark and its time as they were. Caller holds `archiveLock`.
    private func putBackDeletionMark(_ id: UUID, deletedAt: Date?) {
        state.deletedSessionIds.insert(id)
        state.stageDeletionTime(deletedAt, for: id)
    }

    /// Put back a deletion `unmarkAsDeleted` dropped, with the time it had,
    /// so a restore that could not be written loses to nothing it would not
    /// have lost to before. Logged when the deleted list cannot be saved.
    func reinstateDeletion(_ id: UUID, deletedAt: Date?) {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        putBackDeletionMark(id, deletedAt: deletedAt)
        do {
            try state.saveDeletedIndex()
        } catch {
            debugLog("[Archive] ⚠️ Could not save the reinstated deletion of \(id.uuidString.prefix(8)): \(error)", level: .error)
        }
    }

    /// Mark a session as intentionally deleted (`insertDeletionMark`),
    /// whether or not the archive holds it. Lost Sessions and a failed Trash
    /// restore mark through `markAsDeletedUnlessArchived`, which leaves an
    /// archived night unmarked.
    func markAsDeleted(_ id: UUID) throws {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        try insertDeletionMark(id)
    }

    // MARK: - Deletion times

    /// When this device deleted each session, kept in `deletions.json` in the
    /// same write as the tombstone (`ArchiveIndexState.saveDeletedIndex`).
    /// iCloud sync compares it with a restore made on another device:
    /// whichever happened later wins. A deletion recorded without a time
    /// loses to any restore. Safe with or without `archiveLock` held.
    func deletionTime(of id: UUID) -> Date? {
        state.deletionTimes.withLock { $0[id] }
    }

    /// The `UserDefaults` key a build without `deletions.json` kept the times
    /// under. Read, never written: a downgraded build still finds it.
    private static let legacyDeletionTimesKey = "archive.deletionTimes"

    /// The times that key holds, id string → seconds since 1970.
    static func legacyDeletionTimes() -> [String: Any] {
        UserDefaults.standard.dictionary(forKey: legacyDeletionTimesKey) ?? [:]
    }

    /// The ids that key holds: what stands in for the deleted list while no
    /// list file can be read.
    static func idsWithLegacyDeletionTime() -> Set<UUID> {
        Set(legacyDeletionTimes().keys.compactMap(UUID.init(uuidString:)))
    }

    /// Writes `deletions.json` for a list read the legacy way, once it is
    /// read whole (`ArchiveIndexState.deletionRecordsNeedWriting`).
    func writeDeletionRecordsIfNeeded() {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard state.deletionRecordsNeedWriting, !state.deletedIndexReadFailed else { return }
        attempt("Archive.writeDeletionRecords") { try state.saveDeletedIndex() }
    }
}
