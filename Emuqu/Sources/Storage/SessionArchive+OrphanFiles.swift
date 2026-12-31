// Adopting session files on disk that the index does not list (a crash between
// the file write and the index save), never a tombstoned or foreign-key file.

import CryptoKit
import Foundation
import os

extension SessionArchive {
    /// The archive folder's files, or nil (logged) when it cannot be listed.
    private func archiveFiles() -> [URL]? {
        do {
            return try fileManager.contentsOfDirectory(
                at: archiveDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch {
            debugLog("[Archive] reconcileOrphanFiles: failed to enumerate \(archiveDirectory.path): \(error)")
            return nil
        }
    }

    /// Pick up any session files on disk that aren't in the index. These are
    /// typically the result of a crash between the file write and index save
    /// in `archive(_:)`. If the file decodes successfully we re-add it to the
    /// index; otherwise we leave it alone (never auto-delete — the user may
    /// want to recover it manually).
    ///
    /// A file of a tombstoned session, or of one deleted forever
    /// (`ForgottenSessions`), is never adopted, and nothing is adopted while
    /// `index.json` or `deleted.json` cannot be read.
    ///
    /// Sealed files no key here opens are counted
    /// (`sealedWithAnotherKeyCount`) and, like every file that does not
    /// decode, left untouched.
    ///
    /// Runs off-main from `boot()`, so all `index`/
    /// `deletedSessionIds` access must hold `archiveLock`. Snapshot the
    /// current state under the lock, do the slow file decode WITHOUT the
    /// lock, then append under the lock (re-checking so a concurrent
    /// `archive()` write of the same file can't produce a duplicate entry).
    func reconcileOrphanFiles() {
        // With the index unread every session file looks orphaned, and with
        // the deleted list unread a deleted session's leftover file would be
        // adopted back. It runs once both read (`reloadIndexAfterUnlock`).
        // An index that read but did not decode is set aside, and adopting
        // the files is how it is rebuilt, so that case goes ahead.
        let unread = archiveLock.withLock { state.indexReadFailed || state.deletedIndexReadFailed }
        guard !unread, let files = archiveFiles() else { return }
        archiveLock.lock()
        let indexed = IndexedFiles(state.index)
        let deleted = state.deletedSessionIds.union(ForgottenSessions.ids)
        archiveLock.unlock()
        let newEntries = orphanEntries(in: files, indexed: indexed, deleted: deleted)
        guard !newEntries.isEmpty else { return }
        adoptOrphans(newEntries)
    }

    /// The index, both deleted lists (`deleted.json` and `deletions.json`),
    /// the CloudKit sync state sidecars (`sync_state.json` and its kept
    /// unreadable copy, `pending_uploads.json`, `quarantined_uploads.json`,
    /// `quarantine_reasons.json`, `local_only_sessions.json`,
    /// `record_versions.json` — every file `CloudKitSyncState` writes), and
    /// the upload-again requests (`ReuploadRequestJournal`).
    /// They live in the same archive directory
    /// but aren't session files; without this list the reconciler tries
    /// to decode them as HRVSession on every cold launch and logs
    /// "skipping undecodable orphan" warnings forever.
    private var reservedFileNames: Set<String> {
        [
            indexFile.lastPathComponent,
            deletedIndexFile.lastPathComponent,
            DeletionRecords.fileName,
            "sync_state.json",
            "sync_state.unreadable.json",
            "quarantine_reasons.json",
            "pending_uploads.json",
            "quarantined_uploads.json",
            "local_only_sessions.json",
            "record_versions.json",
            ReuploadRequestJournal.fileName
        ]
    }

    /// An index entry for one on-disk file that nothing points at, or nil when
    /// the file isn't an adoptable orphan.
    ///
    /// The hash is over the bytes-as-stored — the orphan file is adopted
    /// untouched. The entry is built by the shared factory so adopted
    /// orphans keep the sleep-stage/dip mirror fields.
    ///
    /// Decoded through the archive's own loader, which decrypts. Session files
    /// are written encrypted, so a plain JSON decode skipped every real orphan
    /// as "undecodable" and a lost index could only be rebuilt by hand.
    private func orphanEntry(
        for file: URL, indexed: IndexedFiles, deleted: Set<UUID>, sealedElsewhere: inout Int
    ) -> SessionArchiveEntry? {
        let name = file.lastPathComponent
        guard file.pathExtension == "json",
              !reservedFileNames.contains(name),
              !indexed.contains(fileNamed: name)
        else { return nil }
        // Skip files of sessions the user deleted, or deleted forever.
        let bareId = (name as NSString).deletingPathExtension
        if let uuid = UUID(uuidString: bareId), deleted.contains(uuid) || indexed.sessionIds.contains(uuid) { return nil }
        guard let data = attempt("Archive.readOrphan", { try Data(contentsOf: file) }),
              let session = decodeOrphan(file, sealedElsewhere: &sealedElsewhere)
        else {
            debugLog("[Archive] reconcileOrphanFiles: skipping undecodable orphan \(name)")
            return nil
        }
        guard !indexed.sessionIds.contains(session.id) else { return nil }
        return SessionArchiveEntry.make(
            from: session, hash: SessionFileCodec.sha256Hex(data), filePath: name
        )
    }

    /// The adoptable orphans among `files`; the sealed ones no key here opens
    /// are counted into `sealedWithAnotherKeyCount`.
    private func orphanEntries(in files: [URL], indexed: IndexedFiles, deleted: Set<UUID>) -> [SessionArchiveEntry] {
        var sealedElsewhere = 0
        let entries = files.compactMap {
            orphanEntry(for: $0, indexed: indexed, deleted: deleted, sealedElsewhere: &sealedElsewhere)
        }
        archiveLock.withLock { state.sealedWithAnotherKeyCount = sealedElsewhere }
        return entries
    }

    /// The orphan as decoded, or nil, with a sealed file no key here opens
    /// counted in `sealedElsewhere`.
    private func decodeOrphan(_ file: URL, sealedElsewhere: inout Int) -> HRVSession? {
        do {
            return try ArchiveStore.loadAndDecodeSessionFile(at: file, decoder: Self.sessionDecoder, encryption: encryption)
        } catch {
            if Self.isSealedWithAnotherKey(error) { sealedElsewhere += 1 }
            debugLog("[Archive] reconcileOrphanFiles: \(file.lastPathComponent) does not open: \(error)")
            return nil
        }
    }

    /// Whether opening a sealed file failed because no key on this device
    /// opens it: the key is missing, or the one here fails authentication.
    /// A Keychain locked for now (`EncryptionManager.isKeyLocked`) and bytes
    /// that opened but did not decode are not that.
    nonisolated static func isSealedWithAnotherKey(_ error: Error) -> Bool {
        if error is CryptoKitError { return true }
        if case .keyNotFound? = error as? EncryptionManager.EncryptionError { return true }
        return false
    }

    /// Append the adoptable orphans under the lock, re-checking so a
    /// concurrent `archive()` write of the same file can't duplicate an entry.
    private func adoptOrphans(_ newEntries: [SessionArchiveEntry]) {
        archiveLock.lock()
        let current = IndexedFiles(state.index)
        let toAdopt = newEntries.filter {
            !current.contains(fileNamed: $0.filePath) && !current.sessionIds.contains($0.sessionId)
        }
        if !toAdopt.isEmpty {
            state.index.append(contentsOf: toAdopt)
            _ = attempt("Archive.save") { try state.saveIndex() }
        }
        archiveLock.unlock()
        if !toAdopt.isEmpty {
            debugLog("[Archive] reconcileOrphanFiles: adopted \(toAdopt.count) orphan session files into index")
        }
    }
}
