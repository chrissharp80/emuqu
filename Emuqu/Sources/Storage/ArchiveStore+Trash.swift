import Foundation

// Deleted sessions' files, kept until they are restored or deleted for good.

extension ArchiveStore {
    // MARK: - Trash

    /// Where deleted sessions' files wait until they are restored or deleted
    /// for good.
    var trashDirectory: URL {
        state.archiveDirectory.appendingPathComponent("Trash", isDirectory: true)
    }

    private func trashURL(for id: UUID) -> URL {
        trashDirectory.appendingPathComponent("\(id.uuidString).session")
    }

    /// Where duplicate cleanup moves the files of the sessions it retires.
    var quarantineDirectory: URL {
        state.archiveDirectory.appendingPathComponent("QuarantinedDuplicates", isDirectory: true)
    }

    /// Copies the session's held file into `quarantineDirectory`, under a
    /// name no file there has (`<id>.json`, or `<id>.<stamp>.json`), before a
    /// copy from iCloud is written over it. The held file stays where it is
    /// until that write replaces it, so a failed write leaves the session as
    /// it was. True when the copy is in place; false (logged) when the
    /// session has no file here or the copy failed.
    func keepHeldFileAside(_ id: UUID) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard let entry = entryById(id) else { return false }
        let fm = state.fileManager
        let held = state.resolveFileURL(for: entry)
        let kept: Void? = attempt("Archive.keepHeldFileAside") {
            try fm.createDirectory(at: quarantineDirectory, withIntermediateDirectories: true)
            let destination = ArchiveMigrations.unusedQuarantineURL(for: held, in: quarantineDirectory, fileManager: fm)
            try fm.copyItem(at: held, to: destination)
        }
        return kept != nil
    }

    /// The session's files held outside the index: its Trash file and every
    /// duplicate of it in quarantine (`<id>.json`, `<id>.<stamp>.json`). Nil
    /// when the quarantine folder exists but cannot be listed, so a caller
    /// cannot take "none" for an answer it does not have.
    func parkedCopies(of id: UUID) -> [URL]? {
        let fm = state.fileManager
        let trashed = [trashURL(for: id)].filter { fm.fileExists(atPath: $0.path) }
        guard fm.fileExists(atPath: quarantineDirectory.path) else { return trashed }
        guard let names = attempt("Archive.listQuarantine", { try fm.contentsOfDirectory(atPath: quarantineDirectory.path) }) else {
            return nil
        }
        let quarantined = names.filter { $0.hasPrefix(id.uuidString) && $0.hasSuffix(".json") }
        return trashed + quarantined.map { quarantineDirectory.appendingPathComponent($0) }
    }

    /// The file is kept, not erased, so a restore brings the session back as
    /// it was. Rebuilding it from its raw beats would lose its tags, notes,
    /// morning feeling and sleep edits, and bring a workout back as an
    /// overnight reading.
    ///
    /// The moved file is dated now, the moment it entered this device's
    /// Trash, which the expiry ages it from (`isPastExpiry`): a move keeps
    /// the date of the session's last write, which would discard an old
    /// session's file at the next launch instead of after 90 days.
    ///
    /// Throws when the file could not be moved; it is then left where it was,
    /// so the caller can put the session back in the index; deleting it there
    /// would lose the copy the Trash exists to keep. A file that is not there has
    /// nothing to keep, and is not an error: an index entry whose file is gone
    /// must still be deletable.
    func moveToTrash(_ fileURL: URL, id: UUID) throws {
        let fm = state.fileManager
        guard fm.fileExists(atPath: fileURL.path) else { return }
        try fm.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
        let destination = trashURL(for: id)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: fileURL, to: destination)
        attempt("Archive.trash.dateMove") { try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path) }
    }

    /// The deleted session exactly as it was archived, or nil when it was
    /// deleted before the trash kept files (or the file cannot be read).
    func trashedSession(_ id: UUID) -> HRVSession? {
        let url = trashURL(for: id)
        guard state.fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let plaintext = try Self.plaintextBytes(Data(contentsOf: url), id: id, encryption: state.encryption)
            return try SessionArchive.sessionDecoder.decode(HRVSession.self, from: plaintext)
        } catch {
            debugLog("[Archive] ⚠️ Trashed session \(id.uuidString.prefix(8)) could not be read: \(error)", level: .warning)
            return nil
        }
    }

    /// Ids of every session file held in the trash.
    var trashedIds: Set<UUID> {
        guard state.fileManager.fileExists(atPath: trashDirectory.path) else { return [] }
        do {
            let names = try state.fileManager.contentsOfDirectory(atPath: trashDirectory.path)
            return Set(names.compactMap { UUID(uuidString: ($0 as NSString).deletingPathExtension) })
        } catch {
            debugLog("[Archive] ⚠️ Could not list the trash: \(error)", level: .warning)
            return []
        }
    }

    /// Marks `id` deleted unless the archive holds it. Asked under
    /// `archiveLock`, with the mark: nothing is marked while the index lists
    /// `id`'s own entry, or, with `followingFolds`, the night it was folded
    /// or retired into (`ArchiveIndexState.resolvedId`), or, while
    /// `index.json` is unread, while `<id>.json` is on disk. A sync, a
    /// recovery or a pull can archive the session after the caller looked,
    /// and a mark on an archived session drops it from the index at the next
    /// launch (`finishInterruptedDrops`) and deletes it on every device.
    ///
    /// The Delete of Lost Sessions follows folds: a recording folded into an
    /// archived night is held there and is not lost. A Trash restore that
    /// could not be written does not: a duplicate the cleanup retired into
    /// its keeper still has its own Trash entry, which the mark keeps.
    /// True when the mark was stored; false, with nothing marked, for a
    /// session the archive holds.
    func markAsDeletedUnlessArchived(_ id: UUID, followingFolds: Bool) throws -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard !holdsLocked(id, followingFolds: followingFolds) else { return false }
        try insertDeletionMark(id)
        return true
    }

    /// Whether the archive holds `id`, as `markAsDeletedUnlessArchived`
    /// reads it. Caller holds `archiveLock`.
    private func holdsLocked(_ id: UUID, followingFolds: Bool) -> Bool {
        if entryById(followingFolds ? state.resolvedId(id) : id) != nil { return true }
        guard state.indexReadFailed || state.indexDecodeFailed else { return false }
        let file = state.archiveDirectory.appendingPathComponent("\(id.uuidString).json")
        return state.fileManager.fileExists(atPath: file.path)
    }

    /// Adds the deletion mark and its time, and saves the deleted list. A
    /// save that throws takes a mark this call added back out of memory, so
    /// the session is not hidden for the rest of the run while the file says
    /// it is not deleted. Caller holds `archiveLock`.
    func insertDeletionMark(_ id: UUID) throws {
        let added = state.deletedSessionIds.insert(id).inserted
        let previousTime = state.deletionTime(of: id)
        state.stageDeletionTime(Date(), for: id)
        do {
            try state.saveDeletedIndex()
        } catch {
            if added { state.deletedSessionIds.remove(id) }
            state.stageDeletionTime(added ? nil : previousTime, for: id)
            throw error
        }
    }

    /// Moves the deletion time of a session still deleted here up to `time`
    /// (iCloud's time for its tombstone), never down. A deletion with no
    /// recorded time keeps none: it predates restore times and loses to any
    /// restore. Saved with the tombstones; a save that throws keeps the
    /// time it had.
    func raiseDeletionTime(_ id: UUID, to time: Date) {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard state.deletedSessionIds.contains(id), let recorded = deletionTime(of: id), recorded < time else { return }
        state.stageDeletionTime(time, for: id)
        guard attempt("Archive.raiseDeletionTime", { try state.saveDeletedIndex() }) == nil else { return }
        state.stageDeletionTime(recorded, for: id)
    }

    /// Deleted sessions older than `ArchiveConstants.trashKeepDays`: Help
    /// says deleted sessions are kept for 90 days. Covers every deleted id, trashed file or not (a
    /// deleted session with only a raw backup is listed in the Trash too).
    /// Aged from when the session entered this device's Trash
    /// (`isPastExpiry`); an id with no date is never treated as expired. The
    /// caller removes each one completely
    /// (`SessionRecoveryService.permanentlyDelete`).
    func expiredDeletionIds() -> [UUID] {
        let cutoff = Self.expiryCutoff()
        return deletedIds.union(trashedIds).filter { isPastExpiry($0, cutoff: cutoff) }
    }

    /// Whether `id` is still an expired deletion, read under `archiveLock`:
    /// the archive does not hold it, it is marked deleted or has a Trash
    /// file, and it is past `ArchiveConstants.trashKeepDays`. The expiry list is made before the
    /// deletions run, so each id is asked again at its turn: one restored
    /// or brought back by a pull since is not deleted for good.
    func isStillExpiredDeletion(_ id: UUID) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard entryById(id) == nil else { return false }
        let listed = state.deletedSessionIds.contains(id) || state.fileManager.fileExists(atPath: trashURL(for: id).path)
        return listed && isPastExpiry(id, cutoff: Self.expiryCutoff())
    }

    private static func expiryCutoff() -> Date {
        Date().addingTimeInterval(-Double(ArchiveConstants.trashKeepDays) * UnitConstants.secondsPerDay)
    }

    /// Aged from the later of the recorded deletion time and the trashed
    /// file's date, which `moveToTrash` sets to when this device moved it
    /// into its Trash. A deletion applied from iCloud keeps the time it was
    /// made on the other device (`delete(_:deletedAt:)`), which can be months
    /// old when this device keeps a copy with an unsent edit in its Trash;
    /// aged by that alone, such a copy would be deleted for good at the next
    /// launch.
    private func isPastExpiry(_ id: UUID, cutoff: Date) -> Bool {
        guard let enteredTrash = [deletionTime(of: id), trashFileDate(id)].compactMap({ $0 }).max() else { return false }
        return enteredTrash < cutoff
    }

    private func trashFileDate(_ id: UUID) -> Date? {
        do {
            return try state.fileManager.attributesOfItem(atPath: trashURL(for: id).path)[.modificationDate] as? Date
        } catch {
            return nil
        }
    }

    /// Removes, under `archiveLock`, the `<id>.json` a failed delete left in
    /// the archive folder (`removeLeftover`) and then the Trash file, so a
    /// write of the session between the index check and a removal cannot have
    /// its file deleted. The leftover goes first: when either removal fails,
    /// the Trash file is still there and the session stays listed in the
    /// Trash. A session the index lists keeps its file; only its Trash file
    /// goes. A session not in the index whose Trash file this removed, or
    /// which is tombstoned, and which has no quarantined copy, leaves the
    /// re-encryption queue; an id with neither a copy nor a tombstone stays
    /// queued (it may be another archive's).
    ///
    /// True when neither file is left. False when one could not be removed
    /// (logged), or the leftover is kept because it may be a live file.
    @discardableResult
    func discardTrashed(_ id: UUID) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        let trashFile = trashURL(for: id)
        guard entryById(id) == nil else { return removeQuietly(trashFile, id: id) }
        let hadTrashFile = state.fileManager.fileExists(atPath: trashFile.path)
        let tombstoned = state.deletedSessionIds.contains(id)
        guard removeLeftover(of: id, tombstoned: tombstoned), removeQuietly(trashFile, id: id) else { return false }
        if hadTrashFile || tombstoned, parkedCopies(of: id)?.isEmpty == true { PendingEncryptionLedger.clear(id) }
        return true
    }

    /// Removes, under `archiveLock`, every copy of each of `ids` that
    /// duplicate cleanup moved into quarantine (`parkedCopies(of:)`, the
    /// Trash file left out): a session deleted forever takes the duplicates
    /// of it, and of the copies retired into it, with it. A session the
    /// index lists keeps them, since an interrupted cleanup puts its file
    /// back from quarantine (`returnInterruptedQuarantines`). An unlisted id whose
    /// copies this removed, left with no Trash file, leaves the
    /// re-encryption queue.
    ///
    /// True when no quarantined copy of an unlisted id is left. False
    /// (logged) when the quarantine cannot be listed or a copy could not be
    /// removed.
    func discardQuarantined(_ ids: [UUID]) -> Bool {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        return ids.filter { entryById($0) == nil }.allSatisfy(discardQuarantinedCopies(of:))
    }

    /// Caller holds the lock: the quarantined copies of the unlisted `id`
    /// removed, and the id cleared from the re-encryption queue once it has
    /// no parked copy left. False when the quarantine cannot be listed or a
    /// copy could not be removed.
    private func discardQuarantinedCopies(of id: UUID) -> Bool {
        guard let parked = parkedCopies(of: id) else { return false }
        let quarantined = parked.filter { $0 != trashURL(for: id) }
        guard quarantined.allSatisfy({ removeQuietly($0, id: id) }) else { return false }
        if !quarantined.isEmpty, parkedCopies(of: id)?.isEmpty == true { PendingEncryptionLedger.clear(id) }
        return true
    }

    /// A delete killed between dropping the session from the index and
    /// moving its file leaves `<id>.json` in the archive folder, tombstoned
    /// and unlisted: restore looks only in the Trash, and the file is not
    /// re-encrypted there. Each such file is moved to the Trash now, as the
    /// delete would have, unless the Trash already holds a copy. Nothing moves
    /// while the index did not load, when an unlisted file may be live.
    func finishInterruptedDeletes() {
        state.archiveLock.lock()
        defer { state.archiveLock.unlock() }
        guard !state.indexReadFailed, !state.indexDecodeFailed,
              let names = attempt("Archive.listForInterruptedDeletes", {
                  try state.fileManager.contentsOfDirectory(atPath: state.archiveDirectory.path)
              }) else { return }
        for name in names where name.hasSuffix(".json") {
            guard let id = UUID(uuidString: String(name.dropLast(".json".count))),
                  state.deletedSessionIds.contains(id), entryById(id) == nil,
                  !state.fileManager.fileExists(atPath: trashURL(for: id).path) else { continue }
            let file = state.archiveDirectory.appendingPathComponent(name)
            attempt("Archive.finishInterruptedDelete") { try moveToTrash(file, id: id) }
            debugLog("[Archive] \(id.uuidString.prefix(8)) was left in the archive folder by an interrupted delete — moved to the Trash", level: .warning)
        }
    }

    /// The `<id>.json` a failed delete left in the archive folder, removed
    /// only for a tombstoned id while the index is complete: otherwise it may
    /// be the session's live file. True when no such file remains. Caller
    /// holds `archiveLock`.
    private func removeLeftover(of id: UUID, tombstoned: Bool) -> Bool {
        let leftover = state.archiveDirectory.appendingPathComponent("\(id.uuidString).json")
        guard state.fileManager.fileExists(atPath: leftover.path) else { return true }
        guard tombstoned, !state.indexReadFailed, !state.indexDecodeFailed else { return false }
        return removeQuietly(leftover, id: id)
    }

    /// Removes `url` if it is there; false (logged) when the removal failed.
    private func removeQuietly(_ url: URL, id: UUID) -> Bool {
        guard state.fileManager.fileExists(atPath: url.path) else { return true }
        do {
            try state.fileManager.removeItem(at: url)
            return true
        } catch {
            debugLog("[Archive] ⚠️ Could not remove \(url.lastPathComponent) of deleted session \(id.uuidString.prefix(8)): \(error)", level: .warning)
            return false
        }
    }
}

/// Sessions the user deleted forever on this device. Neither pull brings
/// back a copy iCloud still holds of one (a session record or a live backup),
/// and the orphan scan does not adopt a file of one. Kept in `UserDefaults`,
/// the most recent `limit` ids. An id that drops off the end is still covered
/// by its iCloud tombstone: a deletion mark is forgotten only once iCloud has
/// confirmed it (`CloudDeletionCoordinator.tombstoneIsSettled`).
enum ForgottenSessions {
    static let defaultsKey = "sessionRecovery.forgottenBackupIds"
    private static let limit = 500

    static var ids: Set<UUID> {
        Set((UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// Adds `id` as the most recent, dropping the oldest beyond `limit`.
    static func remember(_ id: UUID) {
        let defaults = UserDefaults.standard
        let kept = (defaults.stringArray(forKey: defaultsKey) ?? []).filter { $0 != id.uuidString }
        defaults.set(Array((kept + [id.uuidString]).suffix(limit)), forKey: defaultsKey)
    }
}
