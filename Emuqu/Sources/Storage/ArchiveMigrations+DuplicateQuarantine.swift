// Retiring same-night duplicate overnight sessions: the keeper takes each copy's
// user content, the copy's file moves to QuarantinedDuplicates/ and its id is
// tombstoned. Which copies are duplicates is decided in +DuplicateSelection.

import Foundation

extension ArchiveMigrations {
    /// Cleanup: retire same-night overnight duplicate sessions.
    /// CloudKit sync or recovery can create a second session for the same night
    /// with a different UUID and no linkedSessionIds. This method groups overnight
    /// sessions by recovery night (using the user's sleep schedule) and retires
    /// all but the best entry per night. Sessions involved in link relationships
    /// (split-sleep segments) are protected.
    ///
    /// Guarantees:
    /// 1. NOTHING is permanently deleted. Retired files are MOVED
    ///    to a clearly-labeled `QuarantinedDuplicates/` folder inside the
    ///    archive directory (with a README.txt explaining recovery), so a
    ///    wrong call here can never destroy a night of data.
    /// 2. Only TRUE duplicates are retired: the loser's time range must be
    ///    ≥ 85% contained in the keeper's range. Disjoint same-night
    ///    segments are split nights — `relinkSameNightSessions()` links
    ///    them; this method must never touch them. (Deleting them loses
    ///    data: a split night recorded Friday and first opened Sunday would
    ///    lose its second segment unrecoverably, because this runs BEFORE
    ///    relink and the raw RR backup is already marked archived.)
    /// 3. Entries without an `endDate` are skipped — containment can't be
    ///    proven, so nothing is retired on a guess.
    /// 4. Honors `sessionMergeMode == .off` — a user who explicitly
    ///    disabled same-night merging has opted out of same-night cleanup
    ///    too (`_archive` honors this too).
    /// 5. Retired ids get a `archive.deletedSessionIds` tombstone so CloudKit's
    ///    `reconcileLocalDeletions` soft-deletes the remote copy and the
    ///    pull path stops re-downloading it (otherwise each full sync
    ///    re-pulls the "duplicate" and the next launch deletes it again,
    ///    forever).
    /// 6. What the user added to a retired copy (tags, notes, the morning
    ///    feeling, perceived readiness) is carried into the keeper first
    ///    (`carryUserContent`); a copy that cannot be read for it is not
    ///    retired this pass. The tombstone deletes the copy on every device,
    ///    so content left on it is lost everywhere.
    /// 7. A copy holding more beats than its keeper is never retired
    ///    (`keeperCovers`, `FullerCopy`).
    func removeDuplicates() {
        guard archive.state.mergeSettings.mode() != .off else { return }
        let (quarantineWork, changedKeepers) = duplicateQuarantineWork()
        // Posted outside the lock phase 1 held, as every archive change is.
        archive.store.requestReupload(of: changedKeepers)
        guard !quarantineWork.isEmpty else { return }
        // Phase 2: move files to quarantine without holding the lock
        // (releasing the lock between phases lets the main thread sneak in)
        let quarantined = quarantineFiles(quarantineWork.map { ($0.id, $0.url) })
        guard !quarantined.isEmpty else { return }
        let moves = quarantineWork.compactMap { work in
            quarantined[work.id].map { (QuarantineMove(id: work.id, keeper: work.keeper, quarantined: $0, original: work.url), work.hash) }
        }
        retireUnlessWritten(moves)
    }

    /// Phase 3: update archive.index + tombstones under lock, for the copies
    /// not written since phase 1 checked them. Each retired id is kept under
    /// its keeper (`recordFold`) before the tombstones are saved, so a screen
    /// naming it writes to the keeper even after a kill before the index save
    /// (`finishInterruptedMoves`); a listed copy's fold is not followed.
    private func retireUnlessWritten(_ checkedMoves: [(QuarantineMove, String)]) {
        archive.archiveLock.lock()
        defer { archive.archiveLock.unlock() }
        let moves = keepingCopiesWrittenSinceTheCheck(checkedMoves)
        guard !moves.isEmpty else { return }
        do {
            moves.forEach { archive.state.recordFold(of: $0.id, into: $0.keeper) }
            try retireQuarantined(Set(moves.map(\.id)))
        } catch {
            debugLog("[Archive] ⚠️ Failed to save the indexes after quarantining duplicates — moving the files back: \(error)", level: .warning)
            restoreFromQuarantine(moves)
        }
    }

    /// Phase 3, caller holds the lock: a copy written since phase 1 checked
    /// it (an edit in History, a newer copy from iCloud) is no longer the
    /// copy whose content went into its keeper, so it is not retired. Its
    /// quarantined file goes back unless that write already put a newer file
    /// in its place, which then stays and the older one stays in quarantine.
    /// Returns the moves still to retire.
    private func keepingCopiesWrittenSinceTheCheck(_ moves: [(QuarantineMove, String)]) -> [QuarantineMove] {
        let (unchanged, written) = moves.reduce(into: ([QuarantineMove](), [QuarantineMove]())) { split, checked in
            let (move, hash) = checked
            if archive.store.entryById(move.id)?.fileHash == hash { split.0.append(move) } else { split.1.append(move) }
        }
        for move in written {
            debugLog("[Archive] dedupe: \(move.id.uuidString.prefix(8)) was written while it was checked — kept", level: .info)
            guard !archive.fileManager.fileExists(atPath: move.original.path) else { continue }
            attempt("Archive.dedupe.returnWrittenCopy") { try archive.fileManager.moveItem(at: move.quarantined, to: move.original) }
        }
        return unchanged
    }

    /// One retired file: where quarantine put it and where the index expects it.
    private struct QuarantineMove {
        let id: UUID
        let keeper: UUID
        let quarantined: URL
        let original: URL
    }

    /// Phase 3, caller holds the lock: drop the quarantined ids from the
    /// index and tombstone them, tombstones saved first (an index saved
    /// without them would let the orphan scan adopt the files back). A failed
    /// save undoes both in-memory changes, rewrites the tombstone list
    /// without them, and throws; the stored index then still names the
    /// files, so the caller moves them back. The tombstones are dated like
    /// any deletion: an undated one loses to a restore made on another
    /// device, which would bring the duplicate back.
    private func retireQuarantined(_ ids: Set<UUID>) throws {
        let preIndex = archive.state.index
        let preDeleted = archive.state.deletedSessionIds
        let preTimes = archive.state.deletionTimesSnapshot
        archive.state.index.removeAll { ids.contains($0.sessionId) }
        archive.state.deletedSessionIds.formUnion(ids)
        archive.state.stageDeletionTime(Date(), for: ids)
        do {
            try archive.state.saveDeletedIndex()
            ids.forEach { archive.state.betweenFileAndIndex?($0) }
            try archive.state.saveIndex()
        } catch {
            archive.state.index = preIndex
            archive.state.deletedSessionIds = preDeleted
            archive.state.restoreDeletionTimes(preTimes)
            archive.state.sortedEntriesCache = nil
            archive.state.sessionIdLookup = nil
            attempt("Archive.dedupe.rollbackTombstones") { try archive.state.saveDeletedIndex() }
            throw error
        }
    }

    /// Move quarantined files back to where the (restored) index expects them.
    /// Caller holds the lock. A file that will not move back stays retired:
    /// its entry leaves the index again and it keeps its tombstone. The two
    /// saves are tried apart, the index regardless of the tombstones, since
    /// an index naming a file in quarantine fails every read of it. Without
    /// its tombstone a retired duplicate can come back from iCloud, which
    /// costs a duplicate, not a lost night. Whatever does not save stays in
    /// memory for the next save to write, and is logged as an error.
    private func restoreFromQuarantine(_ moves: [QuarantineMove]) {
        let stranded = Set(moves.filter { move in
            attempt("Archive.dedupe.restoreFromQuarantine") {
                try archive.fileManager.moveItem(at: move.quarantined, to: move.original)
            } == nil
        }.map(\.id))
        guard !stranded.isEmpty else { return }
        archive.state.index.removeAll { stranded.contains($0.sessionId) }
        archive.state.deletedSessionIds.formUnion(stranded)
        archive.state.stageDeletionTime(Date(), for: stranded)
        attempt("Archive.dedupe.retireStrandedTombstones") { try archive.state.saveDeletedIndex() }
        if attempt("Archive.dedupe.retireStrandedIndex", { try archive.state.saveIndex() }) == nil {
            debugLog("[Archive] ⚠️ index still names \(stranded.count) quarantined file(s) on disk until the next save", level: .error)
        }
    }

    /// Phase 1: identify duplicates under lock. The
    /// keeper-ranking + containment selection is the pure
    /// `duplicateRetirements(...)`, called on a snapshot of the archive.index;
    /// the lock-held section gathers the snapshot, carries each retired
    /// copy's user content into its keeper (`carryUserContent(to:)`), and maps
    /// the ids that may go back to file URLs, with the file hash checked.
    private func duplicateQuarantineWork() -> (work: [DuplicateWork], changedKeepers: Set<UUID>) {
        archive.archiveLock.lock()
        defer { archive.archiveLock.unlock() }
        let overnightEntries = archive.state.index.filter { $0.sessionType == .overnight }
        let retirements = Self.duplicateRetirements(
            overnightEntries: overnightEntries,
            linkedIds: Self.linkedSessionIdSet(in: overnightEntries),
            schedule: archive.state.mergeSettings.sleepSchedule(),
            now: Date(),
            mergeMode: archive.state.mergeSettings.mode()
        )
        let carried = carryUserContent(to: retirements)
        return (duplicateWork(carried.retirable, of: retirements, entries: overnightEntries), carried.changedKeepers)
    }

    /// One retired copy: its file, the hash it had when checked, and the
    /// keeper that took its user content.
    private struct DuplicateWork {
        let id: UUID
        let url: URL
        let hash: String
        let keeper: UUID
    }

    /// The work for each retirable copy whose entry and keeper are known.
    /// Caller holds `archiveLock`.
    private func duplicateWork(
        _ retirable: [UUID], of retirements: [DuplicateRetirement], entries: [SessionArchiveEntry]
    ) -> [DuplicateWork] {
        let entriesById = Dictionary(entries.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
        let keeperOf = Dictionary(retirements.map { ($0.loser, $0.keeper) }, uniquingKeysWith: { first, _ in first })
        return retirable.compactMap { id in
            guard let entry = entriesById[id], let keeper = keeperOf[id] else { return nil }
            return DuplicateWork(id: id, url: archive.state.resolveFileURL(for: entry), hash: entry.fileHash, keeper: keeper)
        }
    }

    /// Carry each retired copy's user content into its keeper, keeper by
    /// keeper, and return the retired ids whose content is in a keeper. A
    /// keeper or copy that cannot be read, or a keeper that cannot be
    /// written, keeps its copies out of this pass: retiring them would lose
    /// what only they hold. A keeper that changed is stamped, and returned so
    /// the caller queues it to upload again once the lock is released, as any
    /// edit made here is. Caller holds `archiveLock`.
    private func carryUserContent(to retirements: [DuplicateRetirement]) -> (retirable: [UUID], changedKeepers: Set<UUID>) {
        var retirable: [UUID] = []
        var changedKeepers: Set<UUID> = []
        for (keeperId, group) in Dictionary(grouping: retirements, by: \.keeper) {
            guard let carried = carryUserContent(of: group.map(\.loser), intoKeeper: keeperId) else { continue }
            if carried.changed { changedKeepers.insert(keeperId) }
            retirable += carried.retired
        }
        return (retirable, changedKeepers)
    }

    /// Carry into the keeper the content of the copies `loserIds` whose beats
    /// it covers (`keeperCovers`), and write it stamped when that changed it.
    /// Returns those copies, the only ones retired, and whether the keeper
    /// changed. Nil, logged, when a session cannot be read or the keeper
    /// cannot be written. Caller holds `archiveLock`.
    private func carryUserContent(of loserIds: [UUID], intoKeeper keeperId: UUID) -> (retired: [UUID], changed: Bool)? {
        do {
            guard var keeper = try archive.store._retrieve(keeperId) else { return nil }
            let losers = try loserIds.compactMap { try archive.store._retrieve($0) }
            let retired = losers.filter { Self.keeperCovers(keeper, $0) }
            var changed = false
            for loser in retired {
                changed = SessionMerger.carryUserContent(from: loser, into: &keeper) || changed
            }
            guard changed else { return (retired.map(\.id), false) }
            keeper.modifiedAt = CloudKitSessionFreshness.stamp()
            archive.noteReuploadIntent([keeperId])
            _ = try archive.store._archive(keeper, skipSameNightMerge: true)
            return (retired.map(\.id), true)
        } catch {
            debugLog("[Archive] dedupe: could not carry the content of \(loserIds.count) duplicate(s) into \(keeperId.uuidString.prefix(8)) — kept this pass: \(error)", level: .warning)
            return nil
        }
    }

    /// Whether the keeper holds at least as many beats as the copy it would
    /// retire (`FullerCopy`). The ranking reads the index, which holds no
    /// beat count, so a copy holding more of the night than its keeper is
    /// kept, logged; retiring it tombstones it on every device. The keeper
    /// choice is not changed, so every device still keeps the same copy.
    private static func keeperCovers(_ keeper: HRVSession, _ loser: HRVSession) -> Bool {
        guard !FullerCopy.covers(keeper.rrSeries?.points.count ?? 0, loser.rrSeries?.points.count ?? 0) else { return true }
        debugLog("[Archive] dedupe: \(loser.id.uuidString.prefix(8)) holds more beats than keeper \(keeper.id.uuidString.prefix(8)) — kept", level: .warning)
        return false
    }

    /// Move each duplicate's file into QuarantinedDuplicates/, returning where
    /// each one that made it now is. A file that can't be moved keeps its
    /// archive.index entry — better a visible duplicate than an archive.index
    /// pointing at nothing.
    private func quarantineFiles(_ work: [(UUID, URL)]) -> [UUID: URL] {
        let quarantineDir = archive.store.quarantineDirectory
        prepareQuarantineDirectory(at: quarantineDir)
        var quarantined: [UUID: URL] = [:]
        for (id, fileURL) in work {
            quarantined[id] = moveToQuarantine(fileURL, id: id, dir: quarantineDir)
        }
        return quarantined
    }

    /// The quarantined file's new location, or nil when it was not moved. A
    /// file already at the destination (an earlier run quarantined the same
    /// session) is kept, and this one takes a name of its own, so nothing in
    /// quarantine is deleted. A missing source means another dedupe run
    /// (launch housekeeping and a CloudKit pull can overlap) already moved
    /// it: the copy in quarantine IS that file, so it is left alone.
    private func moveToQuarantine(_ fileURL: URL, id: UUID, dir: URL) -> URL? {
        guard archive.fileManager.fileExists(atPath: fileURL.path) else {
            debugLog("[Archive] dedupe: \(id.uuidString.prefix(8)) already moved by another run — skipped")
            return nil
        }
        let destination = Self.unusedQuarantineURL(for: fileURL, in: dir, fileManager: archive.fileManager)
        do {
            try archive.fileManager.moveItem(at: fileURL, to: destination)
            debugLog("[Archive] dedupe: quarantined duplicate \(id.uuidString.prefix(8)) → QuarantinedDuplicates/")
            return destination
        } catch {
            debugLog("[Archive] ⚠️ Failed to quarantine duplicate session file \(id.uuidString.prefix(8)): \(error)", level: .warning)
            return nil
        }
    }

    /// `<name>.json` in `dir`, or `<name>.<ms>.json`, raised past any name
    /// taken, when a file of that name is already there.
    static func unusedQuarantineURL(for fileURL: URL, in dir: URL, fileManager: FileManager) -> URL {
        let plain = dir.appendingPathComponent(fileURL.lastPathComponent)
        guard fileManager.fileExists(atPath: plain.path) else { return plain }
        let base = fileURL.deletingPathExtension().lastPathComponent
        var stamp = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
        while fileManager.fileExists(atPath: dir.appendingPathComponent("\(base).\(stamp).\(fileURL.pathExtension)").path) {
            stamp += 1
        }
        return dir.appendingPathComponent("\(base).\(stamp).\(fileURL.pathExtension)")
    }
}

// MARK: - The duplicate quarantine folder

extension ArchiveMigrations {
    /// Create the duplicate-quarantine folder and its explanatory README
    /// on first use. The README is the "well-labeled" contract: anyone
    /// (including a future debugging session) opening the folder on disk
    /// can tell exactly what these files are and how to restore one.
    func prepareQuarantineDirectory(at dir: URL) {
        if !archive.fileManager.fileExists(atPath: dir.path) {
            do {
                try archive.fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                debugLog("[Archive] ⚠️ Failed to create QuarantinedDuplicates directory: \(error)", level: .warning)
                return
            }
        }
        let readme = dir.appendingPathComponent("README.txt")
        guard !archive.fileManager.fileExists(atPath: readme.path) else { return }
        do {
            try Self.quarantineReadme.data(using: .utf8)?
                .write(to: readme, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            debugLog("[Archive] ⚠️ Failed to write quarantine README: \(error)", level: .warning)
        }
    }

    private static let quarantineReadme = """
    QUARANTINED DUPLICATE SESSIONS — nothing in this folder is lost.

    Each .json file here is a complete archived HRV session (same
    encrypted format as the parent folder) that the duplicate-cleanup
    migration retired because its time range was ≥85% contained in a
    better-ranked session from the same night holding at least as many
    beats. The data was moved here instead of deleted so a wrong call
    can always be undone.

    To restore a session:
    1. Move its .json file back into the parent archive folder.
    2. Remove its UUID (the start of the filename) from deleted.json in
       the parent folder — the tombstone otherwise blocks re-adoption.
    3. Relaunch the app; the orphan-file reconciler re-indexes it.

    Files here are never read by the app and may be deleted manually
    once you are confident the kept sessions are correct.
    """
}
