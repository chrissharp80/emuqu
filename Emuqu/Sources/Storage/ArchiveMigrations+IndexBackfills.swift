// The one-time index backfills: fields added to the index after sessions were
// written (sleep end and segment count, recovery score, end date, mean HR and stress
// index, legacy Elite imports), each read, patched, and marked done per install.

import Foundation

extension ArchiveMigrations {
    /// UserDefaults keys for "this backfill migration has nothing left to
    /// do on this install" flags. Without them every launch would re-filter
    /// the archive.index for nil fields even when 100% of entries are
    /// already backfilled — wasted lock acquisition + O(n) filter on every
    /// cold start. Flags are set after the first pass that reads every
    /// session in the work list (see `runIndexMigration`) and remain set
    /// because the writer contract (`_archive`) populates these fields on
    /// every new session.
    /// removeDuplicates and relinkSameNightSessions are NOT flagged because
    /// they handle state that can re-appear (CloudKit sync importing a
    /// duplicate, a same-night session arriving later).
    private enum MigrationFlag {
        static let recoveryScoresDone = "FlowRecovery.migration.recoveryScores.v1.done"
        static let endDatesDone = "FlowRecovery.migration.endDates.v1.done"
        static let metricsDone = "FlowRecovery.migration.metrics.v1.done"
        static let sleepIndexDone = "FlowRecovery.migration.sleepIndexFields.v1.done"
        static let legacyEliteIndexDone = "FlowRecovery.migration.legacyEliteIndex.v1.done"
    }

    /// One-time migration: backfill `sleepEnd` + `sleepSegmentCount` on
    /// archive.index entries so the history list can show wake time (not
    /// recording-stopped time) and gate the split-night badge on real
    /// sleep gaps rather than recording linkage. Runs only for entries
    /// where both fields are nil; on sessions without a sleep snapshot the
    /// migration is a no-op. 3-phase locking.
    func migrateSleepIndexFields() {
        runIndexMigration(
            flag: MigrationFlag.sleepIndexDone, label: "sleep-index migration",
            needsWork: { $0.sleepEnd == nil && $0.sleepSegmentCount == nil },
            patch: { Self.sleepIndexPatch(entry: $0, session: $1) }
        )
    }

    /// One-time migration: an Elite HRV import saved before
    /// `HRVAnalysisResult.estimatedMetrics` existed put its RMSSD-made stress
    /// index (and, in the first build, an RMSSD-made score) into its index
    /// entry. Its session now decodes without them (`HRVSession.init(from:)`),
    /// so the entry takes the session's values. An entry says nothing of its
    /// source, so every overnight or quick entry carrying a stress index or a
    /// score is read once; workouts and Breathe sessions were never Elite.
    func migrateLegacyEliteImportIndex() {
        runIndexMigration(
            flag: MigrationFlag.legacyEliteIndexDone, label: "legacy Elite index migration",
            needsWork: {
                ($0.sessionType == .overnight || $0.sessionType == .quick)
                    && ($0.stressIndex != nil || $0.recoveryScore != nil)
            },
            patch: { Self.legacyElitePatch(entry: $0, session: $1) }
        )
    }

    /// The entry with the session's stress index and score, for an Elite
    /// import whose entry still holds values the session no longer has; nil
    /// for every other session.
    private static func legacyElitePatch(
        entry: SessionArchiveEntry, session: HRVSession
    ) -> SessionArchiveEntry? {
        guard session.importedMetrics?.source == HRVSession.ImportedMetrics.eliteHRVSource,
              entry.stressIndex != session.stressIndex || entry.recoveryScore != session.recoveryScore
        else { return nil }
        return SessionArchiveEntry(
            sessionId: entry.sessionId, date: entry.date, endDate: entry.endDate,
            fileHash: entry.fileHash, filePath: entry.filePath,
            recoveryScore: session.recoveryScore,
            meanRMSSD: entry.meanRMSSD, meanHR: entry.meanHR,
            stressIndex: session.stressIndex, meanSDNN: entry.meanSDNN,
            tags: entry.tags, notes: entry.notes,
            sessionType: entry.sessionType, linkedSessionIds: entry.linkedSessionIds,
            sleepEnd: entry.sleepEnd, sleepSegmentCount: entry.sleepSegmentCount
        ).mirroringSleepFields(from: session)
    }

    /// Phases 1 and 2 of a backfill: gather the entries `needsWork` picks
    /// (locked), then read each session (unlocked) and build its patch; phase 3
    /// is `applyIndexPatches`. Returns how many entries were patched.
    ///
    /// The done flag is set once a pass has read every session, patched or
    /// not. Setting it only when the work list comes back empty would never
    /// happen: an entry with nothing to patch (a workout has no sleep
    /// fields) stays in the list for good, and every launch would re-read and
    /// decrypt all of them. A session that fails to load, or patches the
    /// index could not save, keep the flag off for a later launch, at most
    /// `MigrationConstants.maxIncompletePasses` passes in all.
    @discardableResult
    private func runIndexMigration(
        flag: String, label: String,
        needsWork: (SessionArchiveEntry) -> Bool,
        patch: (SessionArchiveEntry, HRVSession) -> SessionArchiveEntry?
    ) -> Int {
        if defaults.bool(forKey: flag) { return 0 }
        archive.archiveLock.lock()
        let workItems = archive.state.index.filter(needsWork).map { ($0, archive.state.resolveFileURL(for: $0)) }
        archive.archiveLock.unlock()
        var patches: [(UUID, SessionArchiveEntry)] = []
        var loadedAll = true
        for (entry, fileURL) in workItems {
            guard let session = Self.loadForMigration(at: fileURL, entry: entry, label: label, encryption: archive.encryption) else { loadedAll = false; continue }
            if let patched = patch(entry, session) { patches.append((entry.sessionId, patched)) }
        }
        let saved = applyIndexPatches(patches, label: label)
        SessionDataMigrations.endMigrationPass(key: flag, complete: loadedAll && saved, defaults: defaults)
        return patches.count
    }

    /// Not a bare `decoder.decode(HRVSession.self, from: Data(contentsOf:))`:
    /// that fails on encrypted files ("Unexpected character 'F'"). Route
    /// through the shared dual-format reader so
    /// encrypted + legacy plaintext both decode.
    private static func loadForMigration(
        at fileURL: URL, entry: SessionArchiveEntry, label: String, encryption: EncryptionManager
    ) -> HRVSession? {
        do {
            return try ArchiveStore.loadAndDecodeSessionFile(at: fileURL, decoder: SessionArchive.lightweightSessionDecoder, encryption: encryption)
        } catch {
            debugLog("[Archive] \(label): failed to load session \(entry.sessionId.uuidString.prefix(8)): \(error)", level: .warning)
            return nil
        }
    }

    /// Phase 3 of every migration here: apply the patches under lock and
    /// persist. A no-op when nothing was patched. False when the index could
    /// not be saved: the patches then live only in memory.
    ///
    /// A patch was built from the entry as it stood in phase 1. If the session
    /// was re-archived since, its entry now carries a new file hash, and the
    /// patch would put the old one back — the next read then fails its
    /// integrity check. Such a patch is dropped; the re-archive already wrote a
    /// complete entry.
    @discardableResult
    private func applyIndexPatches(_ patches: [(UUID, SessionArchiveEntry)], label: String) -> Bool {
        guard !patches.isEmpty else { return true }
        archive.archiveLock.lock()
        defer { archive.archiveLock.unlock() }
        for (id, patchedEntry) in patches {
            if let idx = archive.state.index.firstIndex(where: { $0.sessionId == id }),
               archive.state.index[idx].fileHash == patchedEntry.fileHash {
                archive.state.index[idx] = patchedEntry
            }
        }
        do {
            try archive.state.saveIndex()
            return true
        } catch {
            debugLog("[Archive] Failed to save index after \(label): \(error)", level: .warning)
            return false
        }
    }

    /// If neither sleep field resolves, there's nothing to patch — leave the
    /// entry as-is so the fallback chain stays engaged.
    private static func sleepIndexPatch(
        entry: SessionArchiveEntry, session: HRVSession
    ) -> SessionArchiveEntry? {
        let fields = SessionArchive.deriveSleepIndexFields(from: session)
        guard fields.sleepEnd != nil || fields.sleepSegmentCount != nil else { return nil }
        return SessionArchiveEntry(
            sessionId: entry.sessionId,
            date: entry.date,
            endDate: entry.endDate,
            fileHash: entry.fileHash,
            filePath: entry.filePath,
            recoveryScore: entry.recoveryScore,
            meanRMSSD: entry.meanRMSSD,
            meanHR: entry.meanHR,
            stressIndex: entry.stressIndex,
            meanSDNN: entry.meanSDNN,
            tags: entry.tags,
            notes: entry.notes,
            sessionType: entry.sessionType,
            linkedSessionIds: entry.linkedSessionIds,
            sleepEnd: fields.sleepEnd,
            sleepSegmentCount: fields.sleepSegmentCount
        ).mirroringSleepFields(from: session)
    }

    /// One-time migration: patch archive.index entries that have nil recoveryScore
    /// by loading the session and extracting readinessScore from analysisResult.
    /// Uses 3-phase locking: gather work (locked) → disk I/O (unlocked) → apply (locked)
    /// so the main thread is never blocked during file reads.
    func migrateRecoveryScores() {
        runIndexMigration(
            flag: MigrationFlag.recoveryScoresDone, label: "recovery-score migration",
            needsWork: { $0.recoveryScore == nil && $0.meanRMSSD != nil },
            patch: { entry, session in
                session.readinessScore.map { Self.recoveryScorePatch(entry: entry, session: session, readiness: $0) }
            }
        )
    }

    private static func recoveryScorePatch(
        entry: SessionArchiveEntry, session: HRVSession, readiness: Double
    ) -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: entry.sessionId,
            date: entry.date,
            endDate: entry.endDate ?? session.endDate,
            fileHash: entry.fileHash,
            filePath: entry.filePath,
            recoveryScore: readiness,
            meanRMSSD: entry.meanRMSSD,
            meanHR: entry.meanHR ?? session.meanHR,
            stressIndex: entry.stressIndex ?? session.stressIndex,
            meanSDNN: entry.meanSDNN,
            tags: entry.tags,
            notes: entry.notes,
            sessionType: entry.sessionType,
            linkedSessionIds: entry.linkedSessionIds,
            sleepEnd: entry.sleepEnd,
            sleepSegmentCount: entry.sleepSegmentCount
        ).mirroringSleepFields(from: session)
    }

    /// One-time migration: patch archive.index entries that have nil endDate
    /// by reading the actual session from disk. Uses 3-phase locking to
    /// avoid blocking the main thread during file reads.
    func migrateEndDates() {
        runIndexMigration(
            flag: MigrationFlag.endDatesDone, label: "endDate migration",
            needsWork: { $0.endDate == nil },
            patch: { entry, session in
                session.endDate.map { Self.endDatePatch(entry: entry, session: session, endDate: $0) }
            }
        )
    }

    private static func endDatePatch(
        entry: SessionArchiveEntry, session: HRVSession, endDate: Date
    ) -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: entry.sessionId,
            date: entry.date,
            endDate: endDate,
            fileHash: entry.fileHash,
            filePath: entry.filePath,
            recoveryScore: entry.recoveryScore,
            meanRMSSD: entry.meanRMSSD,
            meanHR: entry.meanHR ?? session.meanHR,
            stressIndex: entry.stressIndex ?? session.stressIndex,
            meanSDNN: entry.meanSDNN,
            tags: entry.tags,
            notes: entry.notes,
            sessionType: entry.sessionType,
            linkedSessionIds: entry.linkedSessionIds,
            sleepEnd: entry.sleepEnd,
            sleepSegmentCount: entry.sleepSegmentCount
        ).mirroringSleepFields(from: session)
    }

    /// One-time migration: backfill meanHR and stressIndex in archive.index entries.
    /// These fields were added so trend computation can use the in-memory archive.index
    /// instead of loading sessions from disk. Uses 3-phase locking.
    func migrateMetrics() {
        let patched = runIndexMigration(
            flag: MigrationFlag.metricsDone, label: "metrics migration",
            needsWork: { $0.meanHR == nil && $0.meanRMSSD != nil },
            patch: { Self.metricsPatch(entry: $0, session: $1) }
        )
        if patched > 0 { debugLog("[Archive] Migrated meanHR/stressIndex for \(patched) entries") }
    }

    private static func metricsPatch(
        entry: SessionArchiveEntry, session: HRVSession
    ) -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: entry.sessionId,
            date: entry.date,
            endDate: entry.endDate,
            fileHash: entry.fileHash,
            filePath: entry.filePath,
            recoveryScore: entry.recoveryScore,
            meanRMSSD: entry.meanRMSSD,
            meanHR: session.meanHR,
            stressIndex: session.stressIndex,
            meanSDNN: entry.meanSDNN,
            tags: entry.tags,
            notes: entry.notes,
            sessionType: entry.sessionType,
            linkedSessionIds: entry.linkedSessionIds,
            sleepEnd: entry.sleepEnd,
            sleepSegmentCount: entry.sleepSegmentCount
        ).mirroringSleepFields(from: session)
    }
}
