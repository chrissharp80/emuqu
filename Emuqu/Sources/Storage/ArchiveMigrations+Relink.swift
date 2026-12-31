// Re-linking split-night segments stored without their links: the night's latest
// recording is given the others' ids, and its file and index entry are rewritten
// together or rolled back.

import Foundation

extension ArchiveMigrations {
    /// One night's parent session and the ids it should be linked to.
    private struct RelinkWork {
        let parentEntry: SessionArchiveEntry
        let fileURL: URL
        let otherIds: [UUID]
    }

    /// One successfully re-linked session: its new file hash and link chain.
    private struct RelinkResult {
        let sessionId: UUID
        let hashString: String
        let links: [UUID]
    }

    /// Re-link unlinked same-night overnight sessions: segments of one
    /// split-sleep night that are stored without their links.
    ///
    /// Each night's read-modify-write runs under the lock. Done outside it, a
    /// concurrent archive of the same session (a sleep refresh, a rescore)
    /// could land between the read and the write and be overwritten, or its
    /// new file hash be replaced in the index with a stale one. It is rare work —
    /// only nights with unlinked segments — so the short hold is the right trade.
    func relinkSameNightSessions() {
        let results = relinkWorkItems().compactMap { relinkUnderLock($0) }
        // Rewritten in place, so stale in iCloud: each asked to upload again before its write.
        archive.store.requestReupload(of: Set(results.map(\.sessionId)))
    }

    /// Phase 1: identify groups needing re-link under lock. A night's
    /// recordings are split into sleeps by the user's merge gap
    /// (`SessionMerger.runsWithinGap`, the rule the morning merge uses); the
    /// latest recording of each sleep with more than one becomes the parent
    /// that links the rest. Recordings further apart than the gap are separate
    /// sleeps and are not linked.
    ///
    /// Nights with an entry younger than `dedupeSafetyWindow` wait, the same
    /// rule `removeDuplicates` follows. Linked here, a true duplicate that
    /// arrived the same morning (an iCloud pull) became a protected
    /// split-night segment and was never removed.
    private func relinkWorkItems() -> [RelinkWork] {
        archive.archiveLock.lock()
        defer { archive.archiveLock.unlock() }
        let sleepSchedule = archive.state.mergeSettings.sleepSchedule()
        let overnightEntries = archive.state.index.filter { $0.sessionType == .overnight }
        let gap = archive.state.mergeSettings.mode() == .off ? 0 : archive.state.mergeSettings.gap()
        let now = Date()
        return sleepSchedule.groupedByNight(overnightEntries) { $0.date }
            .filter { $0.count > 1 && !Self.hasRecentEntry($0, now: now) }
            .flatMap { night in SessionMerger.runsWithinGap(night, gap: gap) { SessionMerger.span(of: $0) } }
            .compactMap { relinkWork(for: $0) }
    }

    /// One sleep's work item: its latest recording links the others. Nil
    /// for a sleep of one recording.
    private func relinkWork(for sleep: [SessionArchiveEntry]) -> RelinkWork? {
        let sorted = sleep.sorted { $0.date < $1.date }
        guard sorted.count > 1, let latestEntry = sorted.last else { return nil }
        return RelinkWork(
            parentEntry: latestEntry,
            fileURL: archive.state.resolveFileURL(for: latestEntry),
            otherIds: sorted.dropLast().map(\.sessionId)
        )
    }

    /// One night, locked: skipped when the parent changed since phase 1 (the
    /// next launch looks again), otherwise rewritten and its entry patched.
    /// The index is saved with each night, under the same lock as the file
    /// write: saved once at the end, the cached lookups would keep the old
    /// file hash until then (a read in between would fail its integrity
    /// check), and a crash in between would leave files the stored index
    /// does not match.
    ///
    /// A failed index save puts the parent's previous file and entry back
    /// (`ArchiveStore.rollBackWrite`): the stored index would otherwise keep
    /// the old hash for the rewritten file, and every read of the night would
    /// fail its integrity check after a relaunch. The next launch tries again.
    ///
    /// File and entry change in two steps, so the rewrite carries the marker
    /// every rewrite of an archived session does (`markRewriteStarting`) for
    /// the next launch to re-hash by (`healInterruptedRewrites`); the
    /// upload-again request is recorded before the write.
    private func relinkUnderLock(_ work: RelinkWork) -> RelinkResult? {
        archive.archiveLock.lock()
        defer { archive.archiveLock.unlock() }
        let id = work.parentEntry.sessionId
        guard let idx = archive.state.index.firstIndex(where: { $0.sessionId == id }),
              archive.state.index[idx].fileHash == work.parentEntry.fileHash,
              let prior = priorFile(for: work),
              let session = relinkedSession(work) else { return nil }
        archive.noteReuploadIntent([id])
        archive.store.markRewriteStarting(id)
        defer { archive.store.markRewriteSettled(id) }
        guard let hashString = writeRelinked(session, to: work.fileURL, id: id) else { return nil }
        archive.state.betweenFileAndIndex?(id)
        let result = RelinkResult(sessionId: id, hashString: hashString, links: session.linkedSessionIds ?? [])
        return indexRelinked(result, at: idx, work: work, prior: prior)
    }

    /// Saves the relinked entry, or puts the previous file and entry back
    /// when the save fails. Caller holds the lock.
    private func indexRelinked(
        _ result: RelinkResult, at idx: Int, work: RelinkWork, prior: ArchiveStore.PriorFile
    ) -> RelinkResult? {
        let preIndex = archive.state.index
        archive.state.index[idx] = Self.relinked(archive.state.index[idx], result: result)
        do {
            try archive.state.saveIndex()
        } catch {
            debugLog("[Archive] ⚠️ Failed to save index after re-linking \(result.sessionId.uuidString.prefix(8)) — previous file restored: \(error)", level: .warning)
            archive.store.rollBackWrite(to: preIndex, filePath: work.fileURL, prior: prior, id: result.sessionId)
            return nil
        }
        return result
    }

    /// The parent's file as it is before the rewrite, for the rollback. Nil
    /// (night skipped) when it cannot be read.
    private func priorFile(for work: RelinkWork) -> ArchiveStore.PriorFile? {
        do {
            return try ArchiveStore.PriorFile(at: work.fileURL, id: work.parentEntry.sessionId, fileManager: archive.fileManager)
        } catch {
            debugLog("[Archive] relinkSameNightSessions: cannot read \(work.parentEntry.sessionId.uuidString.prefix(8)) before rewriting it: \(error)", level: .warning)
            return nil
        }
    }

    /// Phase 2 for one night: the parent read and given the links it lacks.
    /// Nil when nothing needed adding or the parent could not be read.
    /// Caller holds the lock.
    ///
    /// Uses the shared full-session decoder — we MUST preserve rrSeries
    /// through the round-trip; the lightweight decoder would erase the strap's
    /// beat-by-beat data on write.
    private func relinkedSession(_ work: RelinkWork) -> HRVSession? {
        guard var session = loadForRelink(work) else { return nil }
        var links = session.linkedSessionIds ?? []
        let missingLinks = work.otherIds.filter { !Set(links).contains($0) }
        guard !missingLinks.isEmpty else { return nil }
        links.append(contentsOf: missingLinks)
        session.linkedSessionIds = links
        return session
    }

    private func loadForRelink(_ work: RelinkWork) -> HRVSession? {
        do {
            // Encrypted-file dual-format reader.
            return try ArchiveStore.loadAndDecodeSessionFile(
                at: work.fileURL, decoder: SessionArchive.sessionDecoder, encryption: archive.encryption
            )
        } catch {
            debugLog("[Archive] relinkSameNightSessions: failed to load session \(work.parentEntry.sessionId.uuidString.prefix(8)): \(error)", level: .warning)
            return nil
        }
    }

    /// Write the re-linked session back over its file, returning the hash of
    /// the bytes as written. Nil when the write failed.
    private func writeRelinked(_ session: HRVSession, to fileURL: URL, id: UUID) -> String? {
        do {
            // Shared codec path. A relink under a locked Keychain falls back
            // to plaintext; `writeArchiveBytes` picks protection per the
            // format actually written and keeps the ledger in step with disk.
            let result = try SessionArchive.SessionFileCodec.encodeForDisk(session, encoder: Self.relinkEncoder, encryption: archive.encryption)
            try writeArchiveBytes(result.bytes, to: fileURL, format: result.format, sessionID: session.id)
            return result.hash
        } catch {
            debugLog("[Archive] ⚠️ Failed to write re-linked session \(id.uuidString.prefix(8)): \(error)", level: .warning)
            return nil
        }
    }

    /// Keeps the historical `.prettyPrinted + .sortedKeys` format for
    /// relink-written files (NOT unified with `_archive`'s compact
    /// `sessionEncoder` — see SessionFileCodec). The hash is computed from the
    /// bytes we write and the archive.index entry is updated in phase 3, so the
    /// encoder formatting choice is self-consistent on read.
    ///
    /// Encoding plaintext and writing raw would silently drop
    /// encryption-at-rest for any session that had been encrypted on disk.
    /// So this matches the `_archive` write path: encode →
    /// encrypt (when EncryptionManager is available) → write → hash the
    /// bytes-as-written. The archive.index `fileHash` must match disk bytes for
    /// `_retrieve`'s integrity check, and hashing plaintext while writing
    /// ciphertext breaks that contract.
    ///
    /// Routed through `SessionFileCodec` (the shared encode →
    /// encrypt-if-available → hash codec) so this site can never drift from
    /// that contract. Its plaintext fallback is the codec's: an `encrypt`
    /// that throws is logged there, and the file is queued for re-encryption
    /// (`writeArchiveBytes`). The write also carries an explicit
    /// protection class, matching every other archive write site: `.atomic`
    /// alone replaces the file and drops the directory-inherited protection
    /// class (which makes reads fail with EPERM, see the note in
    /// `_archive`), and a relinked file written without it can become
    /// unreadable while the device is locked.
    private static let relinkEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    /// Relink only rewrites the file hash + link chain — every other field,
    /// including the sleep-stage / dip mirrors and the quality flag the
    /// AI/voice aggregation gate reads, is carried across unchanged rather
    /// than nulled through the field-by-field initializer.
    private static func relinked(
        _ old: SessionArchiveEntry, result: RelinkResult
    ) -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: old.sessionId, date: old.date, endDate: old.endDate,
            fileHash: result.hashString, filePath: old.filePath,
            recoveryScore: old.recoveryScore, meanRMSSD: old.meanRMSSD,
            meanHR: old.meanHR, stressIndex: old.stressIndex,
            meanSDNN: old.meanSDNN, tags: old.tags, notes: old.notes,
            sessionType: old.sessionType, linkedSessionIds: result.links,
            sleepEnd: old.sleepEnd, sleepSegmentCount: old.sleepSegmentCount,
            deepSleepMinutes: old.deepSleepMinutes, remSleepMinutes: old.remSleepMinutes,
            coreSleepMinutes: old.coreSleepMinutes, awakeMinutes: old.awakeMinutes,
            nocturnalDipPercent: old.nocturnalDipPercent,
            hrvDataQuality: old.hrvDataQuality, modifiedAt: old.modifiedAt,
            healthKitSourced: old.healthKitSourced
        )
    }
}
