import CryptoKit
import Foundation

/// Session archive manager for persistent storage: the API callers hold
/// (`archive`, `update`, `retrieve`, `entries` through `store`) over the
/// mechanics in `ArchiveStore`. Its mutable state, the in-memory index and
/// everything else guarded by the archive lock, lives in `ArchiveIndexState`,
/// which both this and `ArchiveStore` are given; neither holds the other.
final class SessionArchive: Sendable {
    /// Shared archive policy tuning. These thresholds are used at multiple
    /// sites (the 0.85 containment ratio, the 1-hour import-duplicate
    /// window); one named home so the next change can't introduce drift
    /// between independently defined literals.
    enum Tuning {
        /// Fraction of one session's time range that must overlap
        /// another's before they are treated as the SAME recording
        /// (true duplicate) rather than distinct same-night segments.
        /// Used by split-night display normalization AND the dedupe
        /// quarantine gate.
        static let duplicateContainmentRatio: Double = 0.85
        /// Same-night entries younger than this are never deduped —
        /// CloudKit may still be reconciling them.
        static let dedupeSafetyWindow: TimeInterval = 24 * 3600
        /// Import-time window for `sessionExists(for:)`: an external reading
        /// (Elite HRV), which carries a start time but no span, starting
        /// within this of an archived entry counts as already imported.
        static let importDuplicateWindow: TimeInterval = 3600
    }

    // MARK: - Properties

    /// The directory, the lock, the key and the in-memory index: what this
    /// and `ArchiveStore` read and write.
    let state: ArchiveIndexState

    /// The persistence mechanics, built on each access over `state`; it holds
    /// no state of its own.
    var store: ArchiveStore {
        ArchiveStore(state: state)
    }

    var archiveDirectory: URL { state.archiveDirectory }
    var indexFile: URL { state.indexFile }
    var deletedIndexFile: URL { state.deletedIndexFile }
    var fileManager: FileManager { state.fileManager }
    var archiveLock: NSLock { state.archiveLock }
    /// The key the session files and the index are sealed with.
    var encryption: EncryptionManager { state.encryption }

    /// True when permission-denied failures reach more than 10 over the
    /// app session AND the success rate is below 50%. The
    /// Troubleshooting card surfaces a banner only when this is true,
    /// so a one-off transient EPERM doesn't alarm the user.
    /// Reads both counters under `archiveLock` — the increments in
    /// the read primitives run locked, so an unlocked two-field read
    /// here could see a torn pair.
    var hasReadHealthIssue: Bool {
        let counters = readHealthCounters
        return counters.permissionDenied > 10
            && Double(counters.permissionDenied) / Double(max(1, counters.attempts)) > 0.5
    }
    /// Locked snapshot of both read-health counters as one pair
    /// (`ArchiveIndexState.totalReadAttempts`). The diagnostics page renders
    /// "X of Y reads failed" in a single sentence; reading the two counters
    /// individually could see a torn pair across the locked increments in
    /// `retrieve` and `retrieveLightweight`.
    var readHealthCounters: (attempts: Int, permissionDenied: Int) {
        archiveLock.withLock { (state.totalReadAttempts, state.permissionDeniedReadFailures) }
    }
    /// Forget every session held in memory, after "Delete All My Data" has
    /// removed the files. Without this the index stayed in memory until a
    /// restart, and the first save after the purge — a sleep refresh, a tag
    /// edit — wrote every deleted session's metadata back to `index.json`.
    /// The read-failure flags go too: the files they were about are gone, and
    /// a save that first merged the unread index (`mergeIndexThatFailedToLoad`)
    /// failed on the missing file, so every archive write failed until a
    /// relaunch.
    func resetInMemoryStateAfterPurge() {
        archiveLock.withLock { state.resetIndexAfterPurge() }
        resetReadHealthCounters()
    }

    func resetReadHealthCounters() {
        archiveLock.withLock { state.resetReadCounters() }
    }

    /// Whether the in-memory index lists every session `index.json` held
    /// (`ArchiveIndexState.hasCompleteIndex`). Takes `archiveLock`.
    var hasCompleteIndex: Bool { state.hasCompleteIndex }

    /// Whether the index and the deleted list are both read
    /// (`ArchiveIndexState.hasCompleteIndexes`); sync waits for it.
    /// Takes `archiveLock`.
    var hasCompleteIndexes: Bool { state.hasCompleteIndexes }

    /// Session files on disk, sealed, that no key on this device opens, as
    /// the last orphan scan found them (`reconcileOrphanFiles`): an iPhone
    /// restored without the previous phone's Keychain. They are kept as they
    /// are, so a later key can still open them. Takes `archiveLock`.
    var sealedWithAnotherKeyCount: Int {
        archiveLock.withLock { state.sealedWithAnotherKeyCount }
    }

    // MARK: - Shared JSON Coders
    //
    // Allocating a fresh `JSONDecoder()`/`JSONEncoder()` (and re-setting
    // `dateDecodingStrategy = .iso8601`) in every `retrieve`,
    // `retrieveLightweight`, `_archive`, `decodeSession`, `loadIndex`,
    // `saveIndex`, etc. is measurable: with dozens of calls per dashboard
    // load (every session in the visible slice retrieved once), the
    // allocator churn alone shows up in Instruments. `JSONDecoder` and
    // `JSONEncoder` are documented as safe to share across threads as long
    // as their configuration isn't mutated mid-flight, so we keep one of
    // each at module scope and configure them once at first use.
    //
    // The encoder used for session WRITES intentionally keeps
    // `sortedKeys` output formatting — file integrity hashes (SHA256 of the
    // bytes-as-written) depend on byte-deterministic encoding.
    // Do not add `prettyPrinted`, for the same reason.
    static let sessionDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
    static let lightweightSessionDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        d.userInfo[.skipRRSeries] = true
        return d
    }()
    static let sessionEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    /// Encoder for the on-disk index file. Pretty-printed for human
    /// inspection during diagnostics — the index isn't hashed so the
    /// formatting choice is cosmetic.
    ///
    /// NOTE: `archiveBatch` also uses this encoder for SESSION files (a
    /// historical divergence from `_archive`'s compact `sessionEncoder`).
    /// That choice is deliberately preserved — see `SessionFileCodec`.
    static let indexEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    // MARK: - Initialization

    /// `directory` is a test seam: every default-constructed instance points
    /// at the SAME on-disk App Group directory, so test suites that need a
    /// genuinely empty archive ("empty archive must remain empty" contracts)
    /// would read residue left by other suites' killed runs. Passing an
    /// explicit directory gives a hermetic instance; `nil` (production) keeps
    /// the App Group → Documents → tmp fallback chain.
    ///
    /// LAUNCH PERF. `init` is the FIRST @State built, and it runs
    /// synchronously before the first frame. `loadIndex` / `loadDeletedIndex`
    /// are needed here so `entries`/`retrieve` work immediately, but the
    /// orphan reconcile (a full-directory scan + per-orphan decode+SHA256) and
    /// the tombstone mtime walk are NOT needed for first paint and scale with
    /// file count; they would be the biggest synchronous launch cost, so they
    /// wait for `boot()`, which the app calls off the main thread after first
    /// paint.
    init(
        directory: URL?,
        encryption: EncryptionManager,
        sleepScheduleProvider: @escaping () -> SleepSchedule,
        sessionMergeModeProvider: @escaping () -> SessionMergeMode,
        mergeGapProvider: @escaping () -> TimeInterval
    ) {
        state = ArchiveIndexState(
            directory: directory, encryption: encryption,
            mergeSettings: ArchiveIndexState.MergeSettings(
                sleepSchedule: sleepScheduleProvider, mode: sessionMergeModeProvider, gap: mergeGapProvider
            )
        )
        state.createArchiveDirectoryIfNeeded()
        state.loadIndex()
        state.loadDeletedIndex()
        state.loadFoldedIndex()
        observeUnlock()
        // Only log if count is unusual (helps debug archive corruption)
        if state.index.count == 0 || state.index.count > 1000 {
            debugLog("[Archive] Loaded \(state.index.count) sessions from archive")
        }
    }

    /// Deferred launch work: finish the changes a kill interrupted
    /// (`finishInterruptedMoves`, `finishInterruptedDeletes`,
    /// `healInterruptedRewrites`), adopt crash-orphaned session files and emit
    /// the tombstone diagnostic. Kept out of `init` so neither the
    /// directory scan nor the per-tombstone `attributesOfItem` walk blocks
    /// the launch critical path. Idempotent — safe to call once after first
    /// paint, off the main thread. Orphan adoption still happens, just a
    /// beat later; the dashboard tolerates the brief pre-adoption window
    /// (orphans are rare crash-recovery artifacts).
    ///
    /// The per-file protection-class walk is not here. It rewrites the
    /// attributes of every session file on every launch, and running it at
    /// boot would put that metadata write on the same files, at the same
    /// moment, as the dashboard's first read, holding that read up for
    /// seconds. It runs in the launch
    /// housekeeping phase instead, after the dashboard has its data
    /// (`AppLaunchTasks.scheduleMigrationJobs`).
    func boot() {
        launchRepairLock.withLock {
            retryFailedIndexLoad()
            runLaunchRepairs()
        }
        logTombstoneSummary()
    }

    /// The boot steps that each wait for a readable index and deleted list,
    /// and do nothing until then. Caller holds `launchRepairLock`.
    private func runLaunchRepairs() {
        store.finishInterruptedMoves()
        store.finishInterruptedDeletes()
        normalizeIndexIdentity()
        reconcileOrphanFiles()
        healInterruptedRewrites()
    }

    /// Serializes `boot` with `reloadIndexAfterUnlock`, so the two never run
    /// the launch repairs at once.
    private let launchRepairLock = NSLock()

    /// Retries a failed index read on unlock and on activation
    /// (`NotificationTokens.protectedDataMayBeAvailable`), as the settings,
    /// the raw-RR backups and the baseline retry theirs: an app launched in
    /// the background while the phone was locked otherwise kept an empty
    /// index, and sync off, until the next launch.
    private let unlockObservers = NotificationTokens()

    deinit { unlockObservers.removeAll() }

    private func observeUnlock() {
        unlockObservers.observeProtectedDataMayBeAvailable { [weak self] in
            let archive = self
            DispatchQueue.global(qos: .utility).async { archive?.reloadIndexAfterUnlock() }
        }
    }

    /// Merges an index that failed to read into memory once it reads, runs
    /// the launch repairs that waited for it (`runLaunchRepairs`), then
    /// posts `.flowRecoveryArchiveIndexLoaded` (sync runs) and
    /// `.flowRecoveryArchiveChanged` (screens reload). Nothing to do while
    /// the indexes are already readable.
    func reloadIndexAfterUnlock() {
        guard !hasCompleteIndexes else { return }
        let readable = launchRepairLock.withLock { () -> Bool in
            retryFailedIndexLoad()
            guard hasCompleteIndexes else { return false }
            runLaunchRepairs()
            return true
        }
        guard readable else { return }
        debugLog("[Archive] index readable after unlock — launch repairs, sync and screens reload")
        NotificationCenter.default.post(name: .flowRecoveryArchiveIndexLoaded, object: self)
        NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: nil)
    }

    /// A launch read of `index.json` or `deleted.json` can fail while the
    /// file is locked; by boot it usually reads, and the sessions and
    /// tombstones it lists come back for this launch rather than the next one.
    private func retryFailedIndexLoad() {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        attempt("Archive.retryIndexLoad") { try state.mergeIndexThatFailedToLoad() }
        attempt("Archive.retryDeletedIndexLoad") { try state.mergeDeletedIndexThatFailedToLoad() }
    }

    /// Deliberately quiet. A per-tombstone dump (53 entries in the
    /// field) calling `attributesOfItem` per ID on launch means 53
    /// sync filesystem hits + a massive log line every cold start.
    /// The recent-30d
    /// count is the only signal that matters; details on demand
    /// via Settings → Diagnostics → "Scan Archive Directory".
    private func logTombstoneSummary() {
        archiveLock.lock()
        let deletedSnapshot = state.deletedSessionIds
        archiveLock.unlock()
        guard !deletedSnapshot.isEmpty else { return }
        if hasTombstoneNewerThan(Date().addingTimeInterval(-30 * 86_400), in: deletedSnapshot) {
            debugLog("[Archive] deletedSessionIds: \(deletedSnapshot.count) total, at least one within last 30 days — investigate via Diagnostics", level: .warning)
        } else {
            debugLog("[Archive] deletedSessionIds: \(deletedSnapshot.count) total, 0 recent")
        }
    }

    /// Whether any tombstoned session was deleted after `cutoff`, by its
    /// recorded deletion time. A deleted session's file is no longer at
    /// `<id>.json` (it moves to the Trash), so its file date says nothing.
    private func hasTombstoneNewerThan(_ cutoff: Date, in deletedSnapshot: Set<UUID>) -> Bool {
        deletedSnapshot.contains { store.deletionTime(of: $0).map { $0 > cutoff } ?? false }
    }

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
    private func reconcileOrphanFiles() {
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

    /// Includes the CloudKit sync state sidecars (`sync_state.json`,
    /// `pending_uploads.json`, `quarantined_uploads.json`,
    /// `local_only_sessions.json`, `record_versions.json` — every file
    /// `CloudKitSyncState` writes), and the upload-again requests
    /// (`ReuploadRequestJournal`).
    /// They live in the same archive directory
    /// but aren't session files; without this list the reconciler tries
    /// to decode them as HRVSession on every cold launch and logs
    /// "skipping undecodable orphan" warnings forever.
    private var reservedFileNames: Set<String> {
        [
            indexFile.lastPathComponent,
            deletedIndexFile.lastPathComponent,
            "sync_state.json",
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

    // MARK: - Public API

    /// Archive a completed session
    /// - Parameter session: The session to archive
    /// - Returns: Archive entry with file hash
    @discardableResult
    func archive(_ session: HRVSession) throws -> SessionArchiveEntry {
        try archive(session, skipSameNightMerge: false)
    }

    /// Internal archive variant with optional same-night merge skip.
    ///
    /// A CloudKit full-sync pull can trigger dozens of
    /// `sameNightMerge` operations in seconds, each one
    /// re-archiving (full retrieve + merge + re-encode + re-encrypt +
    /// write + hash + index save) on the main thread, freezing the app
    /// for the duration. CloudKit-pulled sessions are already the
    /// authoritative cross-device-merged version of that session-id;
    /// folding them into a same-night local entry is double-merging
    /// and wasted work. The pull path sets `skipSameNightMerge: true`
    /// and we just write the file as-is.
    /// The existing `removeDuplicates` migration handles genuine
    /// stale-night cleanup after the 24-hour safety window.
    ///
    /// Broadcasts on every successful archive so open
    /// surfaces (Dashboard, History, Recovery Report sheet) refresh
    /// automatically. A writer contract requiring each caller to fire
    /// `archiveSignal.notifyChanged()` after archiving is easy to miss:
    /// a call site (sleep refresh, vitals refresh, morning-feeling
    /// persist, etc.) that archives without propagating leaves an open
    /// Recovery Report sheet showing stale numbers until dismissed.
    /// Posting at the archive layer removes that contract and makes
    /// propagation automatic for every writer.
    ///
    /// `ArchiveSignal` (an @MainActor `@Observable`) listens for
    /// this notification and bumps its `version`, which triggers the
    /// SwiftUI `.onChange(of: archiveSignal.version)` observers.
    ///
    /// `requestingReupload: true` is for a change the user made to a session
    /// already in the archive (a feeling, a trim, a sleep edit). CloudKit sync
    /// uploads each id once, so without it the edit never reaches iCloud. A
    /// sleep edit's own values stay on the device (`CloudSessionPayload`).
    /// It also stamps `modifiedAt`, which is how another device that already
    /// holds the session knows this copy is newer and takes it on its next
    /// pull (last writer wins, `CloudKitSessionFreshness`).
    /// Routine rewrites (refreshes, stamps, migrations, re-encryption) leave
    /// it false: a second device rewriting its older copy must not replace
    /// the newer one in iCloud.
    ///
    /// A recording folded into a same-night session (`sameNightMerge`, the
    /// entry then has the other id) changed that session, whatever
    /// `requestingReupload` says: the merge stamped it, and it is queued to
    /// upload again, since its id was uploaded before the merge and the push
    /// takes each id once. The fold is remembered, across launches
    /// (`archivedId(of:)`), so the direct upload that follows, and an edit
    /// made on a screen holding the recording, finds the session the
    /// recording went into. The change is announced under that session's id,
    /// whose beats changed, and under the recording's, which the archive does
    /// not hold, so per-session caches and the baseline drop what they kept
    /// for either.
    @discardableResult
    func archive(_ session: HRVSession, skipSameNightMerge: Bool, requestingReupload: Bool = false) throws -> SessionArchiveEntry {
        var session = session
        if requestingReupload { session.modifiedAt = CloudKitSessionFreshness.stamp() }
        archiveLock.lock()
        let entry: SessionArchiveEntry
        let wasArchived = state.index.contains { $0.sessionId == session.id }
        if requestingReupload && wasArchived { state.reuploadRequests.record([session.id]) }
        do {
            entry = try store._archive(session, skipSameNightMerge: skipSameNightMerge)
        } catch {
            archiveLock.unlock()
            throw error
        }
        let folded = entry.sessionId != session.id
        if folded { state.recordFold(of: session.id, into: entry.sessionId) }
        archiveLock.unlock()
        NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: entry.sessionId)
        if folded { NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: session.id) }
        if folded || (requestingReupload && wasArchived) { postReuploadRequest(for: entry.sessionId) }
        return entry
    }

    /// The id a recording is archived under: its own while the index lists
    /// it, otherwise that of the session it was folded into (a same-night
    /// merge, an import merge) or retired into (duplicate cleanup).
    func archivedId(of id: UUID) -> UUID {
        archiveLock.withLock { state.resolvedId(id) }
    }

    /// Whether the archive holds the night `id` names: under `id`, or under
    /// the session it was folded into (`archivedId(of:)`).
    func holdsNight(_ id: UUID) -> Bool {
        archiveLock.withLock { store.entryById(state.resolvedId(id)) != nil }
    }

    /// Recordings kept under another session's id (`archivedId(of:)`): their
    /// backups are not lost sessions, and their iCloud live backups are done.
    var foldedRecordingIds: Set<UUID> {
        archiveLock.withLock { Set(state.foldedInto.keys) }
    }

    /// `session`, or the archived night it is kept under (`archivedId(of:)`),
    /// read without its beats; `session` when that night cannot be read.
    func night(holding session: HRVSession) -> HRVSession {
        let id = archivedId(of: session.id)
        guard id != session.id else { return session }
        return retrieveLightweightOrLog(id, caller: "SessionArchive.night(holding:)") ?? session
    }

    /// The ids kept under `id` (`archivedId(of:)`): the recordings folded
    /// into it and the copies retired into it, whose beats it holds.
    func idsKept(under id: UUID) -> [UUID] {
        archiveLock.withLock { state.foldedInto.keys.filter { $0 != id && state.resolvedId($0) == id } }
    }

    /// Change fields of the archived copy in place: read, change and write
    /// under one lock, so the change lands on the newest version of the
    /// session. Writing back a copy a screen held changed only the edited
    /// fields in intent, but put back every other field as that screen last
    /// saw it, undoing a score or sleep update made since.
    ///
    /// `requestingReupload: false` is for a change iCloud payloads leave out
    /// (the HealthKit snapshots), or a routine stamp. `true` also stamps
    /// `modifiedAt`, as `archive(_:skipSameNightMerge:requestingReupload:)` does.
    ///
    /// `id` is written exactly: a caller holding an id from before the
    /// archive folded or retired that session (a report, the review card, a
    /// History detail) passes `archivedId(of:)` of it, so the user's edit
    /// lands on the night that holds it. Writers of one copy's own content
    /// (an iCloud copy, a rescore, a stamp) keep their id, so a session
    /// retired while they ran is never written over its keeper.
    func update(_ id: UUID, requestingReupload: Bool = true, _ change: (inout HRVSession) -> Void) throws {
        try updateIfChanged(id, requestingReupload: requestingReupload) { change(&$0); return true }
    }

    /// `update`, for a change that can decide, on the stored copy, to change
    /// nothing: `change` returns whether it changed the session. When it
    /// returns false nothing is written, `modifiedAt` keeps its value and no
    /// re-upload is asked for, so a refused write cannot make an unchanged
    /// copy look like the newest edit to iCloud. Returns whether it wrote.
    @discardableResult
    func updateIfChanged(_ id: UUID, requestingReupload: Bool = true, _ change: (inout HRVSession) -> Bool) throws -> Bool {
        try writeInPlace(id, keeping: nil, requestingReupload: requestingReupload, change)
    }

    /// `updateIfChanged`, for a change that puts the beats of the recording
    /// `recordingId` names into `id`. When it wrote, that recording is kept
    /// under `id` from then on (`archivedId(of:)`), recorded under the same
    /// lock as the write: its backup is then no lost session, and deleting
    /// the night for good deletes that backup with it (`idsKept(under:)`).
    @discardableResult
    func updateIfChanged(
        _ id: UUID, keepingRecording recordingId: UUID, requestingReupload: Bool = true, _ change: (inout HRVSession) -> Bool
    ) throws -> Bool {
        try writeInPlace(id, keeping: recordingId, requestingReupload: requestingReupload, change)
    }

    private func writeInPlace(
        _ id: UUID, keeping recordingId: UUID?, requestingReupload: Bool, _ change: (inout HRVSession) -> Bool
    ) throws -> Bool {
        archiveLock.lock()
        do {
            guard var session = try store._retrieve(id) else { throw ArchiveError.fileNotFound }
            guard change(&session) else {
                archiveLock.unlock()
                return false
            }
            if requestingReupload { stampForReupload(&session) }
            _ = try store._archive(session, skipSameNightMerge: true)
            if let recordingId { state.recordFold(of: recordingId, into: id) }
        } catch {
            archiveLock.unlock()
            throw error
        }
        archiveLock.unlock()
        NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: id)
        if let recordingId { NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: recordingId) }
        if requestingReupload { postReuploadRequest(for: id) }
        return true
    }

    /// An edit's stamp, and its upload-again request recorded before the
    /// write. Caller holds `archiveLock`.
    private func stampForReupload(_ session: inout HRVSession) {
        session.modifiedAt = CloudKitSessionFreshness.stamp()
        state.reuploadRequests.record([session.id])
    }

    /// Ask CloudKit sync to upload this session again
    /// (`ArchiveStore.requestReupload`).
    func postReuploadRequest(for id: UUID) {
        store.requestReupload(of: [id])
    }

    /// Records, on disk, that these sessions are to be uploaded again: called
    /// before the write that changes them, by writers that post the request
    /// once it is done. Does not take `archiveLock`.
    func noteReuploadIntent(_ ids: Set<UUID>) {
        state.reuploadRequests.record(ids)
    }

    /// Retrieve an archived session
    /// - Parameter id: Session ID
    /// - Returns: The session, or nil if not found
    func retrieve(_ id: UUID) throws -> HRVSession? {
        try store.retrieveCounted(id)
    }

    /// Retrieve a session, logging and returning nil on failure instead of throwing.
    /// Use when the caller cannot meaningfully handle the error (e.g., optional enrichment).
    func retrieveOrLog(_ id: UUID, caller: String = #function) -> HRVSession? {
        do {
            return try retrieve(id)
        } catch {
            debugLog("[SessionArchive] \(caller): failed to retrieve \(id.uuidString.prefix(8)): \(error)")
            SessionReadWatch.failures?.record()
            return nil
        }
    }

    /// Lightweight retrieve, logging and returning nil on failure instead of throwing.
    func retrieveLightweightOrLog(_ id: UUID, caller: String = #function) -> HRVSession? {
        do {
            return try retrieveLightweight(id)
        } catch {
            debugLog("[SessionArchive] \(caller): failed to retrieve lightweight \(id.uuidString.prefix(8)): \(error)")
            SessionReadWatch.failures?.record()
            return nil
        }
    }

    /// Retrieve a session without deserializing the heavyweight `rrSeries` field.
    /// Use this for dashboard/list views that only need metadata and analysis results.
    /// Skips hash verification since this is a read-only performance path.
    ///
    /// Holds `archiveLock` ONLY for the index lookup, NOT across
    /// the file read + decrypt + decode. Those touch no shared mutable state
    /// (the file path is captured; decrypt/decode are pure), so keeping the
    /// lock across them would needlessly serialize every retrieve: the
    /// dashboard cold-load fan-out (`recentSessionsAsync`, ~35 sessions) would
    /// decrypt one-at-a-time under this lock, leaving the dashboard on empty
    /// placeholders. Releasing the lock before the file work lets those
    /// decrypts run in PARALLEL. A concurrent delete just makes the read below
    /// throw `fileNotFound`, which `retrieveLightweightOrLog` already handles.
    ///
    /// Same dual-format detection as `_retrieve`.
    /// The lightweight path doesn't verify the index hash (perf-only path,
    /// hence "lightweight"), but it still needs to handle both encrypted and
    /// legacy-plaintext files. Routed through the shared plaintext resolver
    /// so the legacy Format 2 / Format 3 fallback is picked up here too.
    func retrieveLightweight(_ id: UUID) throws -> HRVSession? {
        let fileURL: URL
        do {
            archiveLock.lock()
            defer { archiveLock.unlock() }
            guard let entry = store.entryById(id) else { return nil }
            fileURL = state.resolveFileURL(for: entry)
        }
        do {
            guard fileManager.fileExists(atPath: fileURL.path) else {
                throw ArchiveError.fileNotFound
            }
            let plaintext = try ArchiveStore.plaintextBytes(try Data(contentsOf: fileURL), id: id, encryption: encryption)
            let session = try Self.lightweightSessionDecoder.decode(HRVSession.self, from: plaintext)
            archiveLock.withLock { state.countRead(failure: nil) }
            return session
        } catch {
            archiveLock.withLock { state.countRead(failure: error) }
            throw error
        }
    }
}

/// What the archive's persistence mechanics read and write: where the files
/// are, the lock, the key, the same-night merge settings, and the in-memory
/// index with its tombstones and read counters. `SessionArchive` owns one and
/// builds each `ArchiveStore` over it, so the store reaches this small set
/// and nothing else of the archive. Index persistence (load, merge, save,
/// protection classes) is in `ArchiveIndexIO.swift`.
///
/// `@unchecked Sendable`. Every mutable field (`index`, `sortedEntriesCache`,
/// `sessionIdLookup`, `deletedSessionIds`, the read-failure flags, the folds
/// and the read counters) is guarded by `archiveLock`, and the guarantee is
/// structural rather than incidental:
///
///   • Every non-private member of `SessionArchive` that touches those fields
///     takes `archiveLock` first. Checked member by member, not sampled.
///   • Of the helpers in `ArchiveStore+Internal.swift`, those that touch the
///     fields without locking (`entryById`, `_retrieve`, `dropFromIndex`, …)
///     run under the caller's lock; the leading underscore and
///     `private`/internal scoping mark them as such. The rest take
///     `archiveLock` themselves.
///   • `retrieveLightweight` holds the lock only across index lookups and
///     reads the file outside it. `retrieve` and the writes hold it across
///     their file I/O and decoding, so a long write or full read makes other
///     callers wait.
///
/// The conformance exists because callers legitimately read the archive from
/// background tasks (`FitnessTabView+Sections` detaches its week-workout
/// lookup), and the compiler cannot see a lock-based invariant. A member
/// added anywhere that touches the fields above takes the lock, or goes in
/// `ArchiveStore+Internal.swift` where the convention says the caller already did.
final class ArchiveIndexState: @unchecked Sendable {
    /// The user's same-night merge settings, read when a recording is archived.
    struct MergeSettings {
        let sleepSchedule: () -> SleepSchedule
        let mode: () -> SessionMergeMode
        /// The user's merge gap in seconds: recordings of one night closer than
        /// this are one sleep. Read only when the merge mode is not `.off`.
        let gap: () -> TimeInterval
    }

    let archiveDirectory: URL
    let indexFile: URL
    let deletedIndexFile: URL
    let fileManager = FileManager.default
    let archiveLock = NSLock()
    /// The key the session files and the index are sealed with.
    let encryption: EncryptionManager
    let mergeSettings: MergeSettings
    /// Upload-again requests, kept from before each change they cover.
    let reuploadRequests: ReuploadRequestJournal
    /// Called with the session's id between the two writes of a change a
    /// kill can interrupt: a rewrite's file and its index save, a duplicate
    /// cleanup's tombstones and its index save. It is this archive's own,
    /// read under `archiveLock` like the index, and nil unless its owner set
    /// it: a test sets it to see what a kill there leaves on disk.
    var betweenFileAndIndex: (@Sendable (UUID) -> Void)?

    /// Mutable archive index: every read AND write MUST hold `archiveLock`.
    /// A raw read while a locked writer mutates the CoW array buffer is
    /// undefined behavior (a real crash race; readers such as
    /// `SessionStorageDiagnostic` and `MorningNotificationScheduler` use the
    /// lock-safe `entries` snapshot).
    var index: [SessionArchiveEntry] = []
    /// Cached sorted entries, invalidated whenever `saveIndex()` is called.
    var sortedEntriesCache: [SessionArchiveEntry]?
    /// O(1) session lookup by ID, invalidated alongside sortedEntriesCache.
    var sessionIdLookup: [UUID: SessionArchiveEntry]?
    /// Tombstones for intentionally deleted sessions, same lock contract as
    /// `index`. External callers use the locked `deletedIds` accessor.
    var deletedSessionIds: Set<UUID> = []
    /// Set when `index.json` exists but could not be read at launch, or did
    /// not decode and could not be moved aside; the in-memory index is then
    /// incomplete, and a save reads the file again first.
    var indexReadFailed = false
    /// Set when `index.json` read but did not decode this launch (the bytes
    /// were moved aside and the in-memory index started empty), so the index
    /// does not list the sessions that file held.
    var indexDecodeFailed = false
    /// Sealed session files the last orphan scan found that no key here
    /// opens (`SessionArchive.sealedWithAnotherKeyCount`).
    var sealedWithAnotherKeyCount = 0
    /// The `index.json` entries a newer build wrote that this build would
    /// lose by re-encoding them, kept as read so `saveIndex` writes them back
    /// (`IndexEntriesFromNewerBuild`).
    var newerBuildIndexEntries = IndexEntriesFromNewerBuild()
    /// The same for `deleted.json`: the in-memory tombstones are then only
    /// the ones with a recorded deletion time, until the file reads (or,
    /// undecodable, is moved aside).
    var deletedIndexReadFailed = false
    /// Recordings folded into a same-night session this launch, by their own
    /// id (`SessionArchive.archivedId(of:)`).
    var foldedInto: [UUID: UUID] = [:]

    /// Read-health counters surfaced to
    /// **Settings → Troubleshooting → Archive read health** so a user
    /// hitting the EPERM-storm pattern (1,557 failures in a 7-day debug
    /// log) can SEE the issue rather than discover it via missing
    /// trends and an AI with no context. Both counters are
    /// app-launch-scoped (in memory only); reset by
    /// `DataPurgeService.purgeAllUserData`.
    private(set) var totalReadAttempts: Int = 0
    private(set) var permissionDeniedReadFailures: Int = 0

    /// App Group container first, Documents when it is unavailable. iOS
    /// removes the container with the last app of the group, so neither
    /// location survives deleting the app.
    init(directory: URL?, encryption: EncryptionManager, mergeSettings: MergeSettings) {
        archiveDirectory = directory ?? Self.defaultDirectory(fileManager: .default)
        indexFile = archiveDirectory.appendingPathComponent("index.json")
        deletedIndexFile = archiveDirectory.appendingPathComponent("deleted.json")
        reuploadRequests = ReuploadRequestJournal(directory: archiveDirectory)
        self.encryption = encryption
        self.mergeSettings = mergeSettings
    }

    private static func defaultDirectory(fileManager: FileManager) -> URL {
        if let containerURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupIdentifier) {
            return containerURL.appendingPathComponent(AppConfig.archiveDirectoryName, isDirectory: true)
        }
        if let documentsPath = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            return documentsPath.appendingPathComponent(AppConfig.archiveDirectoryName, isDirectory: true)
        }
        // Fallback to temporary directory (should never happen on iOS)
        debugLog("[Archive] WARNING: Using temporary directory as fallback, iOS may purge sessions written there", level: .error)
        return fileManager.temporaryDirectory.appendingPathComponent(AppConfig.archiveDirectoryName, isDirectory: true)
    }

    /// Count one read of a session file, and a permission-denied failure,
    /// so the Troubleshooting card can surface a recovery prompt when the
    /// EPERM-storm pattern recurs. Every full and lightweight read is
    /// counted. Caller holds `archiveLock`.
    func countRead(failure error: Error?) {
        totalReadAttempts += 1
        guard let error else { return }
        if let nsError = error as NSError?,
           nsError.domain == NSCocoaErrorDomain,
           nsError.code == 257 { // NSFileReadNoPermissionError
            permissionDeniedReadFailures += 1
        } else if let posix = (error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError,
                  posix.domain == NSPOSIXErrorDomain, posix.code == 1 {
            permissionDeniedReadFailures += 1
        }
    }

    /// Caller holds `archiveLock`.
    func resetReadCounters() {
        totalReadAttempts = 0
        permissionDeniedReadFailures = 0
    }

    /// Everything about the sessions held in memory, after "Delete All My
    /// Data" removed the files (`SessionArchive.resetInMemoryStateAfterPurge`).
    /// Caller holds `archiveLock`.
    func resetIndexAfterPurge() {
        index = []
        newerBuildIndexEntries = IndexEntriesFromNewerBuild()
        deletedSessionIds = []
        indexReadFailed = false
        indexDecodeFailed = false
        sealedWithAnotherKeyCount = 0
        deletedIndexReadFailed = false
        foldedInto = [:]
        sortedEntriesCache = nil
        sessionIdLookup = nil
    }
}
