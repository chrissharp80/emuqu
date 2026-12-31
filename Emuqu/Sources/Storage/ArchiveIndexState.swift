// The state the archive's persistence mechanics share: files, lock, key, merge
// settings, and the in-memory index with its tombstones and read counters.

import CryptoKit
import Foundation
import os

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
///   • Of the `ArchiveStore` helpers (`+Write`, `+Read`, `+Deletion`), those that touch the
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
/// background tasks (`FitnessTabView+HomeData` detaches its week-workout
/// lookup), and the compiler cannot see a lock-based invariant. A member
/// added anywhere that touches the fields above takes the lock, or goes in
/// the `ArchiveStore` extension for its job (`+Write`, `+Read`, `+Deletion`),
/// where the convention says the caller already did.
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
    /// The tombstones with their deletion times (`DeletionRecords`).
    let deletionRecordsFile: URL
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
    /// When each tombstoned session was deleted, written with the tombstones
    /// (`saveDeletedIndex`). Changed only while `archiveLock` is held, beside
    /// `deletedSessionIds`; read through its own lock, since some readers do
    /// not hold `archiveLock` and others do.
    let deletionTimes = OSAllocatedUnfairLock<[UUID: Date]>(initialState: [:])
    /// The list was read from `deleted.json` and the `UserDefaults` times;
    /// `boot()` writes `deletions.json` once the list is read whole.
    var deletionRecordsNeedWriting = false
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
    /// The same for the deleted list (`deletions.json`, or `deleted.json`
    /// before it exists): the in-memory tombstones are then only the ones
    /// with a deletion time kept in `UserDefaults`, until the file reads (or,
    /// undecodable, is moved aside).
    var deletedIndexReadFailed = false
    /// The tombstones held in place of the deleted list while it could not
    /// be read; the read replaces them rather than joining them
    /// (`ArchiveIndexState.mergeRead`).
    var standInDeletedIds: Set<UUID> = []
    /// Recordings folded into a same-night session this launch, by their own
    /// id (`SessionArchive.archivedId(of:)`).
    var foldedInto: [UUID: UUID] = [:]

    /// Read-health counters surfaced to
    /// **Settings → More settings → Troubleshooting → Archive read health** so a user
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
        deletionRecordsFile = archiveDirectory.appendingPathComponent(DeletionRecords.fileName)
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
        guard let error, ArchiveAccessFailure.isPermissionDenied(error) else { return }
        permissionDeniedReadFailures += 1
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
        deletionTimes.withLock { $0 = [:] }
        deletionRecordsNeedWriting = false
        indexReadFailed = false
        indexDecodeFailed = false
        sealedWithAnotherKeyCount = 0
        deletedIndexReadFailed = false
        standInDeletedIds = []
        foldedInto = [:]
        sortedEntriesCache = nil
        sessionIdLookup = nil
    }
}
