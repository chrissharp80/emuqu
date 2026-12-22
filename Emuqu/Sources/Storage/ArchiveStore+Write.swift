// Writing one session: the guards that refuse a write that would lose data, the
// same-night merge, the file write, and the index save that rolls the file back
// when it fails. Every member here runs with the caller holding state.archiveLock.

import CryptoKit
import Foundation
import os

extension ArchiveStore {
    /// Internal archive: the caller holds state.archiveLock.
    @discardableResult
    func _archive(_ session: HRVSession, skipSameNightMerge: Bool = false) throws -> SessionArchiveEntry {
        try guardWritable(session)
        let session = try copyToWrite(session)
        if let handled = try sameNightMerge(of: session, skipSameNightMerge: skipSameNightMerge) {
            return handled
        }
        return try writeAndIndex(session)
    }

    /// Refuse writes that would destroy data.
    ///
    /// Prevent re-archiving sessions that were intentionally deleted —
    /// CloudKit sync can race with local deletes and try to re-add the session.
    ///
    /// Schema-version write gate. A payload from a NEWER
    /// schema (e.g. a v2 session pulled from CloudKit onto an older build)
    /// decodes lossily on this build: unknown v2-only keys are silently
    /// dropped by `decodeIfPresent`. Display is fine, but re-archiving
    /// that lossy copy would overwrite the on-disk/cloud file and
    /// permanently destroy the v2-only fields. Refuse the write; the
    /// newer build that understands the payload remains its only writer.
    private func guardWritable(_ session: HRVSession) throws {
        if state.deletedSessionIds.contains(session.id) {
            debugLog("[Archive] Blocked re-archive of deleted session \(session.id.uuidString.prefix(8))")
            throw SessionArchive.ArchiveError.sessionWasDeleted
        }
        if let v = session.sourceSchemaVersion, v > HRVSession.currentSchemaVersion {
            debugLog("[Archive] Blocked re-archive of session \(session.id.uuidString.prefix(8)) from newer schema v\(v) (this build writes v\(HRVSession.currentSchemaVersion)) — re-encoding would destroy fields this build can't decode", level: .warning)
            throw SessionArchive.ArchiveError.newerSchemaVersion(v)
        }
    }

    /// The copy `_archive` writes for `session`: `session` itself, or, when
    /// writing it would drop beats the stored copy holds, the fuller copy.
    ///
    /// A session can reach the archive without its beats: one read through
    /// `retrieveLightweight` (which leaves `rrSeries` nil on purpose), a
    /// rebuilt copy, or an iCloud copy. Writing that copy as it is would
    /// overwrite the night's beats with nothing. That write is refused
    /// (`BeatWriteCheck.wouldDropStoredBeats`), and the copy saved instead is
    /// `session` with the stored beats, logged as a warning with both counts,
    /// so the change the caller made is kept and no night fails to save.
    ///
    /// A stored file that cannot be read or decrypted now (file locked,
    /// encryption key unreachable) throws that read error, so intact beats
    /// are not overwritten. One that was read and decrypted but does not
    /// decode is written over, logged as an error: its beats are already
    /// gone.
    private func copyToWrite(_ session: HRVSession) throws -> HRVSession {
        switch try beatWriteCheck(session) {
        case .writable:
            return session
        case let .wouldDropStoredBeats(stored):
            debugLog("[Archive] refused a write of \(session.id.uuidString.prefix(8)) with no beats over \(stored.points.count) stored beats; saving the fuller copy", level: .warning)
            var fuller = session
            fuller.rrSeries = stored
            return fuller
        }
    }

    /// Whether writing `session` keeps the beats its stored copy holds.
    enum BeatWriteCheck {
        case writable
        /// `session` has no beats and the stored copy holds these.
        case wouldDropStoredBeats(RRSeries)
    }

    /// `copyToWrite`'s check. Throws when the stored copy cannot be read or
    /// decrypted now, so its beats cannot be known to be safe to drop.
    private func beatWriteCheck(_ session: HRVSession) throws -> BeatWriteCheck {
        guard session.rrSeries == nil, state.index.contains(where: { $0.sessionId == session.id }) else {
            return .writable
        }
        switch storedRRSeries(for: session.id) {
        case let .preserved(beats, viaRawDecode):
            if viaRawDecode {
                debugLog("[Archive] hash-checked read of \(session.id.uuidString.prefix(8)) failed; the raw reader found \(beats.points.count) beats, and this write heals the hash", level: .warning)
            }
            return .wouldDropStoredBeats(beats)
        case .noBeatsStored:
            return .writable
        case .unreadable:
            try throwIfStoredBytesUnreadable(session.id)
            debugLog("[Archive] stored copy of \(session.id.uuidString.prefix(8)) read and decrypted but does not decode; writing without beat data (they were already unrecoverable on disk)", level: .error)
            return .writable
        }
    }

    /// Throws the error reading or decrypting the stored file of `id`, if any.
    private func throwIfStoredBytesUnreadable(_ id: UUID) throws {
        guard let readError = storedBytesError(for: id) else { return }
        debugLog("[Archive] stored file for \(id.uuidString.prefix(8)) cannot be read or decrypted now (\(readError)); not writing over its beats", level: .error)
        throw readError
    }

    /// The error reading or decrypting the stored file's bytes, or nil when
    /// they come back as plaintext (or there is no file to protect).
    private func storedBytesError(for id: UUID) -> Error? {
        guard let entry = state.index.first(where: { $0.sessionId == id }) else { return nil }
        let fileURL = state.resolveFileURL(for: entry)
        guard state.fileManager.fileExists(atPath: fileURL.path) else { return nil }
        do {
            _ = try Self.plaintextBytes(try Data(contentsOf: fileURL), id: id, encryption: state.encryption)
            return nil
        } catch {
            return error
        }
    }

    /// What the stored copy of a session actually turned out to hold.
    ///
    /// Three outcomes, not two. With two, a file that reads perfectly well
    /// and simply has no beats in it would be reported as "existing file
    /// unreadable by hash-checked AND raw readers … already unrecoverable on
    /// disk".
    ///
    /// That is not a rare shape. It is every workout recorded without a chest
    /// strap, every GPX or Apple Health import, and every recording that died
    /// before its first beat, and each would log a data-loss error, at
    /// `.error` level, into the user-facing Recent Problems list, on every
    /// re-archive, sending the reader hunting a storage fault that never
    /// happened.
    enum StoredRRSeries {
        /// Beats found. `viaRawDecode` is true when the hash-checked read
        /// failed and the hash-agnostic reader rescued them — worth saying,
        /// because the re-archive then heals the stale hash.
        case preserved(RRSeries, viaRawDecode: Bool)
        /// The file read fine and held no beats. Nothing to preserve, nothing
        /// wrong.
        case noBeatsStored
        /// Neither reader could open the file. The real failure.
        case unreadable
    }

    func storedRRSeries(for id: UUID) -> StoredRRSeries {
        if let existing = hashCheckedRead(id) {
            return existing.rrSeries.map { .preserved($0, viaRawDecode: false) } ?? .noBeatsStored
        }
        guard let entry = state.index.first(where: { $0.sessionId == id }),
              let salvaged = attempt("Archive.storedRRSeries.rawRead", {
                  try Self.loadAndDecodeSessionFile(at: state.resolveFileURL(for: entry), decoder: SessionArchive.sessionDecoder, encryption: state.encryption)
              })
        else { return .unreadable }
        return salvaged.rrSeries.map { .preserved($0, viaRawDecode: true) } ?? .noBeatsStored
    }

    /// The session through the hash-checked reader (`_retrieve`); nil when it
    /// has no entry, or when that read failed (logged) and the raw reader is
    /// to try. Caller holds `archiveLock`.
    private func hashCheckedRead(_ id: UUID) -> HRVSession? {
        do {
            return try _retrieve(id)
        } catch {
            debugLog("[Archive] hash-checked read of \(id.uuidString.prefix(8)) failed, trying the raw reader: \(error)", level: .warning)
            return nil
        }
    }

    /// Prevent same-night overnight duplicates with different UUIDs.
    /// If this is a NEW overnight session (not a re-archive of one we already have)
    /// and the archive holds a copy of the same recording, or a segment of the
    /// same sleep within the user's merge gap, merge data into that session
    /// instead of creating a duplicate (`mergeTarget`). The merge puts both
    /// series on one clock. A recording further than the merge gap from every
    /// other one that night is a separate sleep and is written on its own.
    /// Skip when session has linkedSessionIds — that's an explicit split-sleep
    /// segment (from supersedeSameNightSession), not a sync duplicate.
    ///
    /// Returns the resulting entry when the merge path handled the archive, or
    /// nil when the caller should write `session` standalone.
    ///
    /// When the merge fires, the NEW session's UUID is discarded and
    /// its data is merged into `existing`. The resulting archive entry is keyed
    /// by the OLDER session's UUID and date, so a fresh recording
    /// can appear to "vanish" if it gets folded into an older placeholder-style
    /// entry. The diagnostic log below records each fold so a trace shows it.
    /// A full-read failure on the existing same-night session (transient
    /// decrypt/decode failure, or an entry the id lookup no longer finds)
    /// must NOT fall through to the standalone
    /// write — that would create the exact same-night duplicate this exists to
    /// prevent. It throws instead. Returning the existing entry would report
    /// the new night as archived while its beats went nowhere: every caller
    /// would then flag the raw backup archived and clear the recording marker,
    /// leaving the night in a backup due for deletion. Thrown, the callers
    /// skip both, so the backup stays unarchived and Lost Sessions can recover
    /// the night once the read succeeds.
    ///
    /// A merge that changed the session is an edit made here: it is stamped,
    /// so a device holding the older copy takes this one
    /// (`CloudKitSessionFreshness`), and
    /// `archive(_:skipSameNightMerge:requestingReupload:)` queues it to upload
    /// again.
    private func sameNightMerge(
        of session: HRVSession, skipSameNightMerge: Bool
    ) throws -> SessionArchiveEntry? {
        let isReArchive = state.index.contains { $0.sessionId == session.id }
        let hasExplicitLinks = !(session.linkedSessionIds ?? []).isEmpty
        guard !isReArchive, !skipSameNightMerge, session.sessionType == .overnight, !hasExplicitLinks,
              let gap = sameSleepGap(for: session),
              let existing = mergeTarget(for: session, sameSleepGap: gap)
        else { return nil }
        debugLog("[Archive] sameNightMerge: folding new session \(session.id.uuidString.prefix(8)) (start=\(session.startDate), score=\(session.recoveryScore.map { String(format: "%.2f", $0) } ?? "nil")) into existing \(existing.sessionId.uuidString.prefix(8)) (date=\(existing.date), score=\(existing.recoveryScore.map { String(format: "%.2f", $0) } ?? "nil")) — new UUID will be discarded", level: .warning)
        do {
            guard let existingSession = try _retrieve(existing.sessionId) else {
                throw SessionArchive.ArchiveError.fileNotFound
            }
            return try archiveFold(of: session, into: existingSession)
        } catch {
            debugLog("[Archive] sameNightMerge: failed to retrieve session \(existing.sessionId.uuidString.prefix(8)): \(error) — not archiving the new session this pass", level: .warning)
            throw error
        }
    }

    /// Write the session file, then update and persist the index.
    ///
    /// Write to file atomically, with an explicit protection-class option in
    /// addition to `.atomic`. The directory-level `setAttributes`
    /// in `createArchiveDirectoryIfNeeded` does NOT propagate to NEW files in
    /// all iOS versions, because `.atomic` writes go through a temp file +
    /// rename and the rename can drop the inherited attribute. The new file
    /// is then written with the strict default protection class even though
    /// the directory was downgraded, and reads of just-written session files
    /// fail with EPERM while the device is locked. Setting the option
    /// explicitly here bypasses the inheritance gap.
    ///
    /// If the index save fails, roll back both the in-memory mutation and the
    /// file write so the archive doesn't end up with an orphan file on disk
    /// and a stale index. (A hard crash between the file write and index save
    /// still leaves an orphan; `reconcileOrphanFiles()` on the next launch
    /// picks those up. A rewrite of an archived session killed there leaves
    /// a marker `healInterruptedRewrites()` re-hashes it by.)
    /// A previous file that exists but cannot be read aborts the write:
    /// without its bytes, a failed index save would roll the old entry back
    /// over the new file, and the session would fail its hash check.
    ///
    /// The archive entry stores the relative filename, not an absolute path.
    /// All index fields (incl. meanSDNN + the sleep-stage/dip mirrors) are
    /// populated by the shared factory; see SessionArchiveEntry.make.
    private func writeAndIndex(_ session: HRVSession) throws -> SessionArchiveEntry {
        let fileName = "\(session.id.uuidString).json"
        let filePath = state.archiveDirectory.appendingPathComponent(fileName)
        let (data, hashString, format) = try encodedForDisk(session)
        // Snapshot pre-write state so we can roll back on failure.
        let preIndex = state.index
        let prior = try PriorFile(at: filePath, id: session.id, fileManager: state.fileManager)
        let rewriting = entryById(session.id) != nil
        if rewriting { markRewriteStarting(session.id) }
        defer { if rewriting { markRewriteSettled(session.id) } }
        try writeArchiveBytes(data, to: filePath, format: format, sessionID: session.id)
        state.betweenFileAndIndex?(session.id)
        let entry = SessionArchiveEntry.make(from: session, hash: hashString, filePath: fileName)
        try indexWritten(entry, rollingBackTo: preIndex, filePath: filePath, prior: prior)
        return entry
    }

    /// Indexes the written file; a failed save rolls the write back and throws.
    private func indexWritten(
        _ entry: SessionArchiveEntry, rollingBackTo preIndex: [SessionArchiveEntry], filePath: URL, prior: PriorFile
    ) throws {
        state.index.removeAll { $0.sessionId == entry.sessionId }
        state.index.append(entry)
        do {
            try state.saveIndex()
        } catch {
            rollBackWrite(to: preIndex, filePath: filePath, prior: prior, id: entry.sessionId)
            throw error
        }
    }

    /// The file a write replaces, kept so a failed index save can put it back
    /// as it was: its bytes, and whether it was plaintext queued for
    /// re-encryption (which decides its protection class and ledger entry).
    struct PriorFile {
        let data: Data?
        let existed: Bool
        let wasPendingEncryption: Bool

        init(at url: URL, id: UUID, fileManager: FileManager) throws {
            existed = fileManager.fileExists(atPath: url.path)
            data = existed ? try Data(contentsOf: url) : nil
            wasPendingEncryption = PendingEncryptionLedger.pending.contains(id)
        }
    }

    /// Encode session via the shared write encoder. `sortedKeys` keeps
    /// byte output deterministic so file hashes are stable across build
    /// configs — see SessionArchive.sessionEncoder doc for the integrity contract.
    ///
    /// Encrypt before disk-write so HRV samples
    /// aren't readable from a filesystem image / device backup. Falls
    /// back to plaintext when the key cannot be reached — before the first
    /// unlock after a reboot, when a background task archives the night, or
    /// a Keychain failure — and the file is queued for re-encryption
    /// (docs/adr/README.md, decision 001).
    /// Hash is over the bytes-as-written so the existing integrity
    /// contract still works on read for both formats, and is computed
    /// from the encoded bytes (avoids re-reading from disk).
    private func encodedForDisk(
        _ session: HRVSession
    ) throws -> (Data, String, SessionArchive.SessionFileCodec.DiskFormat) {
        let result = try SessionArchive.SessionFileCodec.encodeForDisk(session, encoder: SessionArchive.sessionEncoder, encryption: state.encryption)
        return (result.bytes, result.hash, result.format)
    }

    /// Restore the pre-write state after a failed index save. Caller
    /// holds state.archiveLock (`writeAndIndex`, and the relink migration's
    /// `relinkUnderLock`).
    ///
    /// `state.saveIndex()` nils the derived caches before persisting; on a failed
    /// save we restore `state.index` but must also drop those caches so a stale
    /// state.sortedEntriesCache/state.sessionIdLookup can't keep serving the rolled-back
    /// entry. If the file rollback itself fails, the on-disk index is left
    /// mid-write while the in-memory one has been restored — the one
    /// divergence in this file a later read cannot detect, so it must be loud.
    ///
    /// The previous bytes go back with the protection class and ledger entry
    /// they had: plaintext awaiting re-encryption keeps
    /// `.completeFileProtectionUnlessOpen` and stays queued. When there was no file before, the new one is removed
    /// and its ledger entry cleared.
    func rollBackWrite(
        to preIndex: [SessionArchiveEntry], filePath: URL, prior: PriorFile, id: UUID
    ) {
        state.index = preIndex
        state.sortedEntriesCache = nil
        state.sessionIdLookup = nil
        if let previous = prior.data {
            let format: SessionArchive.SessionFileCodec.DiskFormat =
                prior.wasPendingEncryption ? .plaintextPendingEncryption : .encrypted
            attempt("archive.index.rollbackWrite") {
                try writeArchiveBytes(previous, to: filePath, format: format, sessionID: id)
            }
        } else if !prior.existed {
            PendingEncryptionLedger.clear(id)
            attempt("archive.index.rollbackRemove") {
                try state.fileManager.removeItem(at: filePath)
            }
        }
    }
}
