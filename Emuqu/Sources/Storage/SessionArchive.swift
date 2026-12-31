import CryptoKit
import Foundation
import os

/// Session archive manager for persistent storage: the API callers hold
/// (`archive`, `update`, `retrieve`, `entries` through `store`) over the
/// mechanics in `ArchiveStore`. Its mutable state, the in-memory index and
/// everything else guarded by the archive lock, lives in `ArchiveIndexState`,
/// which both this and `ArchiveStore` are given; neither holds the other.
///
/// Setup, boot and the unlock retry live here; archiving and in-place
/// updates are in `+Write`, reads in `+Retrieve`, folded recordings in
/// `+FoldedRecordings`, orphan-file adoption in `+OrphanFiles`.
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

    /// Which unstamped workouts Apple Health supplied whole, read once for
    /// every reader of this archive (`FactArchive`); lives as long as the
    /// archive.
    let healthKitSources = HealthKitSourceLedger()

    /// The persistence mechanics, built on each access over `state`; it holds
    /// no state of its own.
    var store: ArchiveStore {
        ArchiveStore(state: state)
    }

    var archiveDirectory: URL { state.archiveDirectory }
    var indexFile: URL { state.indexFile }
    var deletedIndexFile: URL { state.deletedIndexFile }
    var deletionRecordsFile: URL { state.deletionRecordsFile }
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
            store.writeDeletionRecordsIfNeeded()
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
            store.writeDeletionRecordsIfNeeded()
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
}

extension SessionArchive {
    /// The one-shot launch migrations over this archive.
    var migrations: ArchiveMigrations {
        ArchiveMigrations(archive: self)
    }

    typealias MergeOutcome = SessionMerger.MergeOutcome
}
