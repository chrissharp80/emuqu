import Foundation
import os

/// Manages durable sync state for CloudKitSyncManager: which sessions have been
/// uploaded, which are pending retry, and failure counts for backoff.
///
/// Kept apart from CloudKitSyncManager so persistence I/O stays out of sync logic.
///
/// No `CKServerChangeToken` is persisted here: `CloudKitSyncManager.pullRemoteChanges()`
/// uses a `CKQuery` + cursor pagination path rather than
/// `CKFetchRecordZoneChangesOperation`.
struct CloudKitSyncState {

    /// Session IDs that have been successfully uploaded to CloudKit
    var uploadedSessionIds: Set<UUID> = []

    /// Session IDs that failed to upload and need retry
    var pendingUploadIds: Set<UUID> = []

    /// Session IDs QUARANTINED from upload because they hit a PERMANENT prep
    /// error (integrity hash mismatch / newer-schema) that retrying can never
    /// fix. Kept OUT of the pending set so they stop re-attempting every sync
    /// (the repeated "prep failed … integrity check failed" log spam), but the
    /// session file on disk is UNTOUCHED — quarantine is reversible via
    /// `clearQuarantine`, and surfaced to the user via
    /// `CloudKitSyncManager.quarantinedCount`. No silent data loss.
    var quarantinedSessionIds: Set<UUID> = []

    /// Why each quarantined session was held back. A quarantined id with no
    /// reason (quarantined by an older build) reads as `.unknown`
    /// (`quarantineReason(of:)`). Written with the quarantine queue.
    private(set) var quarantineReasons: [UUID: QuarantineReason] = [:]

    /// Session IDs that stay on this device because they were read out of
    /// Apple Health whole (`CloudSessionPayload.isHealthKitSourced`). Kept out
    /// of every push, so each is examined once rather than on every cycle.
    var localOnlySessionIds: Set<UUID> = []

    /// Consecutive failures per session for exponential backoff. In memory
    /// only: a relaunch starts every session's backoff over.
    var uploadFailureCounts: [UUID: Int] = [:]

    /// A pull has read iCloud to its end with no error during this launch
    /// (`CloudKitSyncManager.notePullRead`). In memory only: the Trash
    /// expiry waits for it (`CloudKitSyncManager.mayExpireTrash`).
    var pullCompletedThisLaunch = false

    /// The sessions whose iCloud records the latest such pull left unread
    /// without an error: awaiting their key, or from a newer app version.
    /// In memory only: the Trash expiry leaves them, and the nights they are
    /// kept under, until a pull reads them
    /// (`SessionRecoveryService.trashEntriesMayExpire`).
    var unreadThisLaunch: Set<UUID> = []

    /// The server record version (`CKRecord.recordChangeTag`) each session's
    /// copy here matches: set when this device saves the record or imports
    /// it. Two copies stamped in the same second are told apart by it
    /// (`CloudKitSessionFreshness.onTie`). Written with the uploaded set.
    private(set) var recordVersions: [UUID: String] = [:]

    /// False until `loadAll` has read the files (or `resetAll` emptied
    /// them). The saves wait for it: written before then, the near-empty
    /// in-memory sets replaced `sync_state.json`, and the load that followed
    /// re-pushed the whole archive.
    private(set) var isLoaded = false

    /// Ids taken out of the uploaded / pending sets before `loadAll`. The
    /// merge with the files must not put them back: a re-upload request
    /// (`markRemoved`) made during launch migrations would otherwise be
    /// re-marked uploaded from `sync_state.json` and never pushed.
    private var uploadedRemovedBeforeLoad: Set<UUID> = []
    private var pendingRemovedBeforeLoad: Set<UUID> = []

    /// True while `sync_state.json` could not be read: its bytes are kept at
    /// `unreadableSyncStateURL`, which also carries this across launches.
    /// Which sessions iCloud holds is then unknown, so no archived session is
    /// pushed as missing until a full iCloud listing rebuilds the uploaded set
    /// (`rebuildUploadedSet`), and a session kept on this device is treated as
    /// possibly in iCloud.
    private(set) var uploadedSetUnknown = false

    private let syncStateURL: URL

    private var unreadableSyncStateURL: URL {
        syncStateURL.deletingLastPathComponent().appendingPathComponent("sync_state.unreadable.json")
    }
    private var pendingQueueURL: URL {
        syncStateURL.deletingLastPathComponent().appendingPathComponent("pending_uploads.json")
    }

    private var quarantineQueueURL: URL {
        syncStateURL.deletingLastPathComponent().appendingPathComponent("quarantined_uploads.json")
    }

    private var quarantineReasonsURL: URL {
        syncStateURL.deletingLastPathComponent().appendingPathComponent("quarantine_reasons.json")
    }

    private var localOnlyURL: URL {
        syncStateURL.deletingLastPathComponent().appendingPathComponent("local_only_sessions.json")
    }

    private var recordVersionsURL: URL {
        syncStateURL.deletingLastPathComponent().appendingPathComponent("record_versions.json")
    }

    init(syncStateURL: URL) {
        self.syncStateURL = syncStateURL
    }

    // MARK: - Load

    /// Merges what is on disk into the in-memory sets, so a mark made before
    /// the load (an upload, a re-upload request, a deletion) is kept rather
    /// than replaced: ids added before the load stay, and ids removed before
    /// it are not read back from the files.
    mutating func loadAll() {
        loadSyncState()
        loadPendingQueue()
        loadQuarantineQueue()
        quarantineReasons.merge(Self.readQuarantineReasons(at: quarantineReasonsURL)) { current, _ in current }
        localOnlySessionIds.formUnion(Self.readUUIDs(at: localOnlyURL, label: "local-only list"))
        recordVersions.merge(Self.readVersions(at: recordVersionsURL)) { current, _ in current }
        isLoaded = true
        uploadedRemovedBeforeLoad.removeAll()
        pendingRemovedBeforeLoad.removeAll()
        // Remove the change-token blob older builds stored: nothing reads it,
        // and on those installs it would otherwise sit as orphan bytes.
        UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.cloudKitChangeToken)
    }

    private mutating func loadSyncState() {
        uploadedSetUnknown = FileManager.default.fileExists(atPath: unreadableSyncStateURL.path)
        guard FileManager.default.fileExists(atPath: syncStateURL.path) else { return }
        do {
            let uuidStrings = try JSONDecoder().decode([String].self, from: Data(contentsOf: syncStateURL))
            uploadedSessionIds.formUnion(Set(uuidStrings.compactMap { UUID(uuidString: $0) }).subtracting(uploadedRemovedBeforeLoad))
            debugLog("[CloudKit] Loaded sync state: \(uploadedSessionIds.count) uploaded sessions")
        } catch {
            keepUnreadableSyncState(error)
        }
    }

    /// Moves the unreadable file aside, read error or not: a move needs no
    /// access to its contents, so it works while the phone is locked, and no
    /// save can then write a near-empty set over it. When a kept file is
    /// already there, that older one stays and this one is removed; the
    /// rebuild reads neither.
    private mutating func keepUnreadableSyncState(_ error: any Error) {
        debugLog("[CloudKit] Sync state unreadable (\(error)) — kept aside; archived sessions wait for a full iCloud listing before any upload", level: .error)
        uploadedSetUnknown = true
        let (url, asideURL) = (syncStateURL, unreadableSyncStateURL)
        attempt("CloudKit.keepUnreadableSyncState") {
            if FileManager.default.fileExists(atPath: asideURL.path) {
                try FileManager.default.removeItem(at: url)
            } else {
                try FileManager.default.moveItem(at: url, to: asideURL)
            }
        }
    }

    /// After a whole iCloud listing: every archived session the listing
    /// holds counts as uploaded, except one queued to upload again (an edit
    /// iCloud holds an older copy of), which stays out of the set as every
    /// pending session does, so the push still sends it. The archived
    /// sessions the listing lacks are left to the push. The kept file goes
    /// once the set is saved (`dropUnreadableSyncState`).
    mutating func rebuildUploadedSet(inCloud remoteIds: Set<UUID>, archived: Set<UUID>) {
        uploadedSessionIds.formUnion(archived.intersection(remoteIds).subtracting(pendingUploadIds))
        uploadedSetUnknown = false
    }

    /// Removes the kept unreadable file once the rebuilt set is on disk.
    func dropUnreadableSyncState() {
        guard !uploadedSetUnknown, !hasUnsavedBookkeeping,
              FileManager.default.fileExists(atPath: unreadableSyncStateURL.path) else { return }
        let asideURL = unreadableSyncStateURL
        attempt("CloudKit.dropUnreadableSyncState") { try FileManager.default.removeItem(at: asideURL) }
    }

    private mutating func loadPendingQueue() {
        guard FileManager.default.fileExists(atPath: pendingQueueURL.path) else { return }
        do {
            let data = try Data(contentsOf: pendingQueueURL)
            let uuidStrings = try JSONDecoder().decode([String].self, from: data)
            pendingUploadIds.formUnion(Set(uuidStrings.compactMap { UUID(uuidString: $0) }).subtracting(pendingRemovedBeforeLoad))
            debugLog("[CloudKit] Loaded pending queue: \(pendingUploadIds.count) sessions awaiting retry")
        } catch {
            debugLog("[CloudKit] Failed to load pending queue: \(error)", level: .error)
        }
    }

    private mutating func loadQuarantineQueue() {
        guard FileManager.default.fileExists(atPath: quarantineQueueURL.path) else { return }
        do {
            let data = try Data(contentsOf: quarantineQueueURL)
            let uuidStrings = try JSONDecoder().decode([String].self, from: data)
            quarantinedSessionIds.formUnion(uuidStrings.compactMap { UUID(uuidString: $0) })
            if !quarantinedSessionIds.isEmpty {
                debugLog("[CloudKit] Loaded quarantine: \(quarantinedSessionIds.count) corrupt session(s) held back from sync")
            }
        } catch {
            debugLog("[CloudKit] Failed to load quarantine queue: \(error)", level: .error)
        }
    }

    // MARK: - Save
    //
    // Both saves are offered in async (preferred) and sync flavors. The async
    // variants run on the main actor, where every caller is: they snapshot
    // the relevant IDs and queue the JSON encode + atomic write on
    // `writeQueue` there, then wait for it. The sync variants write on the
    // same queue and wait for it.

    /// One serial queue for every write of these files, so they land in the
    /// order they were made. A write from its own detached task had no order:
    /// an older snapshot could land last and undo a mark in the file (a Trash
    /// restore's re-upload request, say), and after a relaunch the session
    /// counted as uploaded. Each save takes its snapshot and queues its write
    /// on the main actor without suspending in between (a nonisolated async
    /// save would first hop to the global executor, where two saves could
    /// queue in either order), so the queue's order is the order of the
    /// snapshots.
    private static let writeQueue = DispatchQueue(label: "com.emuqu.cloudkit.syncstate.write", qos: .utility)

    /// The files whose last write failed, by path. A write that succeeds
    /// takes its file off; one that fails puts it on. Shared by every write
    /// (they run on `writeQueue`), read by `hasUnsavedBookkeeping`.
    private static let failedWrites = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Whether the last write of any of this state's files failed, so what is
    /// on disk is older than what this sync did. A sync that ends with this
    /// set is not reported as done (`CloudKitSyncManager.finishSuccessfulSync`).
    var hasUnsavedBookkeeping: Bool {
        let paths = Set([syncStateURL, pendingQueueURL, quarantineQueueURL, quarantineReasonsURL, localOnlyURL, recordVersionsURL].map(\.path))
        return Self.failedWrites.withLock { !$0.isDisjoint(with: paths) }
    }

    /// Records whether the write of `url` landed.
    private static func noteWrite(of url: URL, succeeded: Bool) {
        failedWrites.withLock { failed in
            if succeeded { failed.remove(url.path) } else { failed.insert(url.path) }
        }
    }

    /// Queue `write` on `writeQueue`, before the first suspension, and return
    /// once it has run. On the main actor, as its callers are, so the write
    /// is queued in the order they call.
    @MainActor
    private static func enqueueWrite(_ write: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writeQueue.async {
                write()
                continuation.resume()
            }
        }
    }

    func saveSyncState() {
        guard isLoaded else { return Self.logSkippedSave("sync state") }
        Self.writeQueue.sync(execute: uploadBookkeepingWrite())
    }

    @MainActor
    func saveSyncStateAsync() async {
        guard isLoaded else { return Self.logSkippedSave("sync state") }
        await Self.enqueueWrite(uploadBookkeepingWrite())
    }

    /// The write of the uploaded set and the record versions, with the
    /// pending queue written first in the same step. "Upload it again"
    /// (`markRemoved`) takes a session out of the uploaded set and puts it in
    /// the pending set; written apart, a kill between the two saves left it
    /// in neither on disk, and the next pull, finding iCloud holding it,
    /// marked the older iCloud copy uploaded (`CloudPullCoordinator.isKnownLocally`).
    /// Pending first, and the uploaded set only once the pending queue
    /// landed: a kill or failure in between leaves the session in both, which
    /// costs one upload, never a lost change.
    private func uploadBookkeepingWrite() -> @Sendable () -> Void {
        let (uploaded, pending, versions) = (uploadedSessionIds, pendingUploadIds, recordVersions)
        let (url, pendingURL, versionsURL) = (syncStateURL, pendingQueueURL, recordVersionsURL)
        return {
            guard Self.writeUUIDsSync(pending, to: pendingURL, label: "pending queue") else {
                Self.noteWrite(of: url, succeeded: false)
                return
            }
            Self.writeUUIDsSync(uploaded, to: url, label: "sync state")
            Self.writeVersionsSync(versions, to: versionsURL)
        }
    }

    func savePendingQueue() {
        guard isLoaded else { return Self.logSkippedSave("pending queue") }
        let (snapshot, url) = (pendingUploadIds, pendingQueueURL)
        Self.writeQueue.sync { _ = Self.writeUUIDsSync(snapshot, to: url, label: "pending queue") }
    }

    @MainActor
    func savePendingQueueAsync() async {
        guard isLoaded else { return Self.logSkippedSave("pending queue") }
        let snapshot = pendingUploadIds
        let url = pendingQueueURL
        await Self.enqueueWrite {
            Self.writeUUIDsSync(snapshot, to: url, label: "pending queue")
        }
    }

    func saveQuarantineQueue() {
        guard isLoaded else { return Self.logSkippedSave("quarantine queue") }
        let write = quarantineWrite()
        Self.writeQueue.sync { write() }
    }

    @MainActor
    func saveQuarantineQueueAsync() async {
        guard isLoaded else { return Self.logSkippedSave("quarantine queue") }
        await Self.enqueueWrite(quarantineWrite())
    }

    /// Writes the quarantined ids and their reasons as they are now.
    private func quarantineWrite() -> @Sendable () -> Void {
        let (ids, idsURL) = (quarantinedSessionIds, quarantineQueueURL)
        let reasons = quarantineReasons.mapValues(\.rawValue)
        let reasonsURL = quarantineReasonsURL
        return {
            Self.writeUUIDsSync(ids, to: idsURL, label: "quarantine queue")
            Self.writeStringMapSync(reasons, to: reasonsURL, label: "quarantine reasons")
        }
    }

    @MainActor
    func saveLocalOnlyAsync() async {
        guard isLoaded else { return Self.logSkippedSave("local-only list") }
        let snapshot = localOnlySessionIds
        let url = localOnlyURL
        await Self.enqueueWrite {
            Self.writeUUIDsSync(snapshot, to: url, label: "local-only list")
        }
    }

    /// The ids stored at `url`; empty, with the failure logged, when the file
    /// is missing or unreadable.
    private static func readUUIDs(at url: URL, label: String) -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let uuidStrings = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
            return Set(uuidStrings.compactMap(UUID.init(uuidString:)))
        } catch {
            debugLog("[CloudKit] Failed to load \(label): \(error)", level: .error)
            return []
        }
    }

    /// The versions stored at `url`; empty, with the failure logged, when the
    /// file is missing or unreadable. Every session then counts as one whose
    /// version is not known (`CloudKitSessionFreshness.onTie`).
    private static func readVersions(at url: URL) -> [UUID: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            return keyedByUUID(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url)))
        } catch {
            debugLog("[CloudKit] Failed to load record versions: \(error)", level: .error)
            return [:]
        }
    }

    /// The stored map with its keys parsed; a key that is not a UUID is
    /// dropped, and of two spellings of one UUID the first is kept.
    private static func keyedByUUID(_ stored: [String: String]) -> [UUID: String] {
        let pairs = stored.compactMap { idString, version in UUID(uuidString: idString).map { ($0, version) } }
        return Dictionary(pairs) { first, _ in first }
    }

    private static func writeVersionsSync(_ versions: [UUID: String], to url: URL) {
        writeStringMapSync(versions, to: url, label: "record versions")
    }

    private static func writeStringMapSync(_ map: [UUID: String], to url: URL, label: String) {
        do {
            let stored = Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString, $0.value) })
            try JSONEncoder().encode(stored).write(to: url, options: .atomic)
            noteWrite(of: url, succeeded: true)
        } catch {
            debugLog("[CloudKit] Failed to save \(label): \(error)", level: .error)
            noteWrite(of: url, succeeded: false)
        }
    }

    /// The reasons stored at `url`, a raw value this build does not know as
    /// `.unknown`; empty, with the failure logged, when the file is missing
    /// or unreadable (every quarantined id then reads as `.unknown`).
    private static func readQuarantineReasons(at url: URL) -> [UUID: QuarantineReason] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            return keyedByUUID(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url)))
                .mapValues(QuarantineReason.init(stored:))
        } catch {
            debugLog("[CloudKit] Failed to load quarantine reasons: \(error)", level: .error)
            return [:]
        }
    }

    /// The marks stay in memory and are written by the first save after
    /// `loadAll` merges them with the files.
    private static func logSkippedSave(_ label: String) {
        debugLog("[CloudKit] \(label) save held until the sync state has loaded")
    }

    /// True when the write landed.
    @discardableResult
    private static func writeUUIDsSync(_ ids: Set<UUID>, to url: URL, label: String) -> Bool {
        do {
            let uuidStrings = ids.map { $0.uuidString }
            let data = try JSONEncoder().encode(uuidStrings)
            try data.write(to: url, options: .atomic)
            noteWrite(of: url, succeeded: true)
            return true
        } catch {
            debugLog("[CloudKit] Failed to save \(label): \(error)", level: .error)
            noteWrite(of: url, succeeded: false)
            return false
        }
    }

    // MARK: - Mutation Helpers

    mutating func markUploaded(_ sessionId: UUID) {
        _ = uploadedSessionIds.insert(sessionId)
        removePending(sessionId)
        uploadFailureCounts.removeValue(forKey: sessionId)
    }

    /// Out of the uploaded set, and kept out of the load's merge.
    private mutating func removeUploaded(_ sessionId: UUID) {
        _ = uploadedSessionIds.remove(sessionId)
        if !isLoaded { uploadedRemovedBeforeLoad.insert(sessionId) }
    }

    /// Out of the pending set, and kept out of the load's merge.
    private mutating func removePending(_ sessionId: UUID) {
        _ = pendingUploadIds.remove(sessionId)
        if !isLoaded { pendingRemovedBeforeLoad.insert(sessionId) }
    }

    /// The server version this device's copy now matches, after it saved the
    /// record or imported it, or has read, after it kept the beats only that
    /// version held (`CloudPullCoordinator.keepRemoteBeats`). A save or fetch
    /// that returned no change tag leaves the version as it was.
    mutating func noteRecordVersion(_ version: String?, of sessionId: UUID) {
        guard let version else { return }
        recordVersions[sessionId] = version
    }

    mutating func markFailed(_ sessionId: UUID) {
        _ = pendingUploadIds.insert(sessionId)
        uploadFailureCounts[sessionId, default: 0] += 1
    }

    /// Clear a session's accumulated failure count so it retries promptly (no
    /// backoff) on the next cycle — used after a self-repair fixes a previously
    /// permanent failure so the long prior backoff doesn't delay the now-good upload.
    mutating func clearFailureCount(_ sessionId: UUID) {
        uploadFailureCounts.removeValue(forKey: sessionId)
    }

    /// Quarantine a session whose upload prep hit a PERMANENT error (no key
    /// opens it, corrupt file, newer schema), keeping why. Removes it from the
    /// retry set so it stops spamming the sync every cycle; the file on disk
    /// is left intact (reversible).
    mutating func markQuarantined(_ sessionId: UUID, reason: QuarantineReason) {
        _ = quarantinedSessionIds.insert(sessionId)
        quarantineReasons[sessionId] = reason
        removePending(sessionId)
        uploadFailureCounts.removeValue(forKey: sessionId)
    }

    /// Reversible un-quarantine so the session is re-attempted next sync (e.g. a
    /// user "retry" action, or after the file is repaired). Pass nil to clear all.
    mutating func clearQuarantine(_ sessionId: UUID? = nil) {
        if let sessionId {
            _ = quarantinedSessionIds.remove(sessionId)
            quarantineReasons.removeValue(forKey: sessionId)
        } else {
            quarantinedSessionIds.removeAll()
            quarantineReasons.removeAll()
        }
    }

    /// Why `sessionId` was quarantined; `.unknown` when no reason was kept.
    func quarantineReason(of sessionId: UUID) -> QuarantineReason {
        quarantineReasons[sessionId] ?? .unknown
    }

    /// "Upload it again." Pending as well as not-uploaded: the pull re-marks
    /// any session that exists both here and in iCloud as uploaded, which is
    /// right for one this device never changed and wrong for one it did — the
    /// pending flag is how the pull tells the two apart, and without it edits
    /// queued behind the 25-per-cycle push limit never left the device.
    mutating func markRemoved(_ sessionId: UUID) {
        removeUploaded(sessionId)
        _ = pendingUploadIds.insert(sessionId)
    }

    /// The session stays on this device: nothing about it is pushed, and it
    /// does not count as uploaded.
    mutating func markLocalOnly(_ sessionId: UUID) {
        _ = localOnlySessionIds.insert(sessionId)
        removeUploaded(sessionId)
        removePending(sessionId)
        uploadFailureCounts.removeValue(forKey: sessionId)
    }

    /// The session no longer exists — deleted on this device or another. Unlike
    /// `markRemoved`, which means "upload it again", nothing about it is left
    /// to push: a pending id for a deleted session would be retried, fail to
    /// retrieve, and be retried again on every cycle.
    mutating func markDeleted(_ sessionId: UUID) {
        removeUploaded(sessionId)
        removePending(sessionId)
        uploadFailureCounts.removeValue(forKey: sessionId)
        recordVersions.removeValue(forKey: sessionId)
    }

    /// Wipe all in-memory and on-disk sync state. Called by the user-initiated
    /// "Delete All My Data" Settings action. Does NOT touch remote CloudKit
    /// records — `CloudKitSyncManager.deleteAllRemoteData()` handles those
    /// (it deletes the custom zones, then calls back into this reset).
    mutating func resetAll() {
        isLoaded = true
        uploadedSetUnknown = false
        uploadedSessionIds.removeAll()
        pendingUploadIds.removeAll()
        quarantinedSessionIds.removeAll()
        quarantineReasons.removeAll()
        localOnlySessionIds.removeAll()
        uploadFailureCounts.removeAll()
        recordVersions.removeAll()
        uploadedRemovedBeforeLoad.removeAll()
        pendingRemovedBeforeLoad.removeAll()
        UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.cloudKitChangeToken)
        // On the write queue, behind any save still queued: one landing after
        // the removal would write the bookkeeping back.
        let urls = [syncStateURL, unreadableSyncStateURL, pendingQueueURL, quarantineQueueURL, quarantineReasonsURL, localOnlyURL, recordVersionsURL]
        Self.writeQueue.sync { Self.removeFiles(urls) }
    }

    /// Remove each file; a failure is logged.
    private static func removeFiles(_ urls: [URL]) {
        for url in urls {
            _ = attempt("CloudKitSyncState.remove") { try FileManager.default.removeItem(at: url) }
        }
    }
}
