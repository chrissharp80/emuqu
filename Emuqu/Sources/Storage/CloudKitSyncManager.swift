import CloudKit
import Combine
import CryptoKit
import Foundation
import os
import UIKit

/// Manages iCloud sync of HRV sessions via CloudKit private database.
/// Sessions upload after each completed recording. New devices pull all history on first launch.
/// Offline-first — CloudKit is best-effort, never blocks the app.
///
/// State, wiring and account handling live here; the batch push, the direct
/// upload, the full sync, conflicts, the record payload and the status counts
/// are in the `CloudKitSyncManager+` files named for each.
@Observable
@MainActor
final class CloudKitSyncManager {
    // MARK: - Singleton

    // MARK: - Published State

    var syncState: SyncState = .idle
    /// Timestamp the syncState entered `.syncing`. Used to detect a
    /// stuck sync — see the "Sync timed out" path in `performFullSync`.
    /// Reset to nil whenever syncState transitions back to .idle or .error.
    var syncingStartedAt: Date?
    /// Sticky for this app launch: set when the pull's query finds the
    /// record type or its index missing from the production schema
    /// (`CloudSchemaFault.containerSchema`). Once
    /// this is true, push/pull/delete/live-backup short-circuit until the
    /// app is restarted — without this, a permanent server-side
    /// configuration error spins forever, hammering battery and stalling
    /// the main actor (each retry runs retrieve+decrypt+encode+compress
    /// per session).
    var schemaUnavailable = false
    /// A stop on every upload after a container-wide save failure
    /// (`CloudErrorKind.containerWide`); nil while uploads may run.
    /// `saveUpload` refuses while it holds, for the batch push and the
    /// direct upload alike.
    var pushStop: PushStop?
    /// Sessions whose record iCloud refused, with the `CKError.Code` raw
    /// value (`CloudErrorKind.heldBack`). Not tried again until the session
    /// is edited (`uploadSession`) or the app relaunches; counted in
    /// Settings, and the sync is not "Up to date" while any is held.
    var heldBackByServer: [UUID: Int] = [:]
    /// The session-record fields this launch found the production schema
    /// without; uploads leave them off once it has (`saveUpload`).
    @ObservationIgnored let optionalFields = CloudOptionalFields()
    /// Uploaded sessions the previous pull's listing did not contain. Only a
    /// session missing from two listings in a row is queued again: the query
    /// index updates asynchronously, so one just saved by the push can be
    /// absent from the listing that follows it.
    var missingFromLastListing: Set<UUID> = []
    /// The message behind a sync that stays stopped (schema unavailable, no
    /// usable iCloud account), written into `syncState` when it stops. Kept
    /// apart from `syncState` so the account-change path can tell which error
    /// it may clear; no screen reads it directly.
    private(set) var lastPermanentErrorMessage: String?
    /// Set by `pullRemoteChanges()` when the pull failed for a reason its
    /// internal catch would otherwise swallow with a debug log. Without it the
    /// full-sync body would treat a swallowed pull failure as success: it
    /// would stamp `lastSyncDate` and show "Up to date" while cross-device
    /// restore never works (uploads fine, nothing ever comes down). Checked
    /// in `performFullSyncBody` so a failed pull
    /// surfaces as `.error` and does NOT advance `lastSyncDate`.
    var lastPullErrorMessage: String?
    /// Set by `pushPendingSessions()` (cleared at its start) when a session
    /// could not be prepared for a reason the user can act on
    /// (`CloudSyncError`, e.g. the encryption key being unavailable). Like a
    /// pull error, it ends the full sync as `.error` without advancing
    /// `lastSyncDate`, so nothing reads "Up to date" while no session backs up.
    var lastPushErrorMessage: String?
    /// Set when a deletion could not be written to iCloud during this sync
    /// (`CloudDeletionCoordinator.performUploadDeletion`); it is retried next
    /// sync, and until then the sync is not shown as up to date.
    var lastDeletionErrorMessage: String?
    /// Records the last complete pull could not open because this device
    /// does not hold their key yet (another device's, still travelling
    /// through iCloud Keychain, or never arriving with iCloud Keychain off).
    /// Not a failure, so the sync is still stamped, but not "Up to date"
    /// either: those sessions are in iCloud and not on this iPhone
    /// (`isUpToDate`, `SyncCompletion.waitingForKeys`).
    var recordsAwaitingKeyCount = 0

    /// Hard ceiling on how long a sync body can run before the watchdog
    /// resets it. 120s covers a legitimate full sync of a few hundred
    /// records on a slow network; anything beyond that is hung.
    let syncStuckThresholdSec: TimeInterval = 120
    /// Timestamp of the last observed sync PROGRESS (a pushed record, a pulled
    /// page, a processed remote record). The body watchdog (`withProgressWatchdog`)
    /// fails the sync only when this goes stale by `syncStuckThresholdSec` — i.e.
    /// genuinely wedged — rather than at a fixed wall-clock deadline, which would
    /// fail healthy syncs that run close to two minutes while still
    /// pushing/pulling records. A sync can take as long as it needs as
    /// long as it keeps moving.
    var lastSyncProgressAt: Date = .distantPast
    func noteSyncProgress() { lastSyncProgressAt = Date() }
    // There is no per-call timeout; the "stuck at .syncing forever"
    // protection is the BODY-level timeout above (`syncStuckThresholdSec`).
    /// Incremented each time pullRemoteChanges() archives new sessions.
    /// Observers (e.g. MainTabView) can trigger a session refresh on change.
    var pullVersion: Int = 0
    var lastSyncDate: Date? {
        didSet {
            if let date = lastSyncDate {
                UserDefaults.standard.set(date, forKey: UserDefaultsKeys.cloudKitLastSyncDate)
            } else {
                UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.cloudKitLastSyncDate)
            }
        }
    }

    enum SyncState: Equatable {
        case idle
        case syncing
        case error(String)
    }

    // MARK: - CloudKit Configuration

    let container = CKContainer(identifier: AppConfig.iCloudContainerIdentifier)
    var privateDB: CKDatabase { container.privateCloudDatabase }
    let recordType = "HRVSession"
    let zoneID = CKRecordZone.ID(zoneName: "HRVSessions", ownerName: CKCurrentUserDefaultName)

    // MARK: - Local State

    var state: CloudKitSyncState

    // MARK: - Live backup and wiring

    @ObservationIgnored private(set) lazy var liveBackup = CloudKitLiveBackupManager(
        settingsManager: settingsManager,
        archiveKey: archive.encryption,
        ensureZone: { [weak self] in try await self?.ensureZoneExists() ?? () },
        confirmAccount: { [weak self] in await self?.accountGuard.confirmAccount() == .confirmed },
        zoneGone: { [weak self] in _ = await self?.accountGuard.zoneWasDeleted() }
    )

    /// Whether the custom zone has been created (`noteZoneCreated`)
    var zoneCreated: Bool {
        get { UserDefaults.standard.bool(forKey: UserDefaultsKeys.cloudKitZoneCreated) }
        set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.cloudKitZoneCreated) }
    }

    let settingsManager: SettingsManager
    let archive: SessionArchive
    /// The settings record's sync, whose zone and stored copy follow this
    /// manager's resets and scrubs.
    let settingsSync: CloudKitSettingsSync

    /// Serializes concurrent sync operations (upload, delete, full sync) so
    /// they can't interleave at await points and race on `state` mutations.
    /// Not a `while inFlight { Task.yield() }` busy-wait, which pins the
    /// main actor under contention.
    let syncSerializer = SyncSerializer()

    /// Token for the `.CKAccountChanged` observer (sign in/out
    /// of iCloud mid-run), kept for the manager's lifetime — the process-long
    /// singleton, so it is never removed. Without an
    /// account-change listener, signing out of
    /// iCloud during a session fails silently — sync just stops working
    /// with no state change the UI could surface.
    @ObservationIgnored private let observers = NotificationTokens()
    @ObservationIgnored let accountConfirmation: @Sendable () -> Bool

    var settings: UserSettings {
        settingsManager.settings
    }

    /// Whether session data may be written to iCloud right now.
    ///
    /// The sync toggle alone is not enough: onboarding asks about iCloud only
    /// on its backup page, and until onboarding is finished the user has not
    /// made that choice, whatever the toggle holds, so nothing is uploaded. Reading
    /// (the pull) is not gated here — it brings the user's own records back
    /// from their own container and writes nothing about them to it. A session
    /// held back by this gate stays pending and goes up with the next sync.
    /// Nothing is uploaded while "Delete All My Data" runs (`PurgeGate`).
    var cloudUploadsAllowed: Bool {
        settings.iCloudSyncEnabled && settings.hasCompletedOnboarding && !PurgeGate.isPurging
    }

    /// Saves an upload's `record`, if uploads are still allowed at the moment
    /// the save starts: sync on, the confirmed account signed in, the schema
    /// available and the task not cancelled. Every upload checks this at its
    /// start too, but preparing one (reading, sealing, a conflict's fetch)
    /// awaits, and sync can be switched off or the account change during
    /// that wait. Checked here, right before the request, nothing starts
    /// after that. A save already sent cannot be called back. A save the
    /// server refuses is sent once more without the fields the production
    /// schema may not have yet (`CloudOptionalFields`).
    func saveUpload(_ record: CKRecord) async throws -> CKRecord {
        guard cloudUploadsAllowed, !schemaUnavailable, isAccountConfirmed, !Task.isCancelled,
              !(pushStop?.holds(at: Date()) ?? false) else {
            throw CloudUploadStopped()
        }
        let database = privateDB
        return try await optionalFields.save(record) { try await database.save($0) }
    }

    // MARK: - Init

    /// The app's manager is `shared`, whose bookkeeping is at
    /// `resolveSyncStateURL()`, and it reads the process's account confirmation (`isAccountConfirmed`).
    /// A test builds its own over its archive, settings, sync-state file and account confirmation, so it
    /// neither reads nor rewrites the app's sync bookkeeping, and an account change the system announces
    /// while the test runs does not reach it.
    init(
        settingsManager: SettingsManager, archive: SessionArchive, settingsSync: CloudKitSettingsSync, syncStateURL: URL,
        accountConfirmation: @escaping @Sendable () -> Bool = { CloudAccountIdentity.isConfirmed }
    ) {
        self.settingsManager = settingsManager
        self.archive = archive
        self.settingsSync = settingsSync
        self.accountConfirmation = accountConfirmation
        // Cold-start: keep init lightweight — only
        // construct the URL + empty state container. The disk read of
        // sync_state.json (potentially KB of uploaded-session UUIDs) is
        // deferred to boot(), which fires from `RootView.task` after first
        // frame paints. `CloudKitSyncState` holds its saves until that load,
        // so a CloudKit upload that lands during the boot gap doesn't
        // overwrite the file and trigger a re-upload of every session.
        state = CloudKitSyncState(syncStateURL: syncStateURL)
        observeReuploadSignals()
        observeArchiveIndexLoaded()
        observers.add(Self.observeAccountChanges { [weak self] in
            // Unconfirmed at once, before the status check: nothing is read
            // or written until the new account has been checked.
            CloudAccountIdentity.noteAccountChanged()
            Task { @MainActor [weak self] in await self?.accountChange.handle() }
        })
    }

    /// React to iCloud account changes (sign out / switch Apple ID
    /// mid-run). Without this, a signed-out account silently breaks sync with no
    /// UI feedback. On fire we re-check the container account status and surface
    /// a signed-out state via the existing error fields the UI already reads.
    private static func observeAccountChanges(_ handler: @escaping @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .CKAccountChanged,
            object: nil,
            queue: .main
        ) { _ in handler() }
    }

    /// Cold-start: post-first-frame catch-up. Loads
    /// the persisted sync state from disk (uploaded-session set, pending
    /// queue, change tokens) and reads `lastSyncDate` from UserDefaults.
    /// Idempotent — subsequent calls short-circuit on `didBootSyncState`.
    @MainActor
    func boot() {
        guard didBootSyncState.setIfClear() else { return }
        state.loadAll()
        lastSyncDate = UserDefaults.standard.object(forKey: UserDefaultsKeys.cloudKitLastSyncDate) as? Date
        if zoneCreated || lastSyncDate != nil { noteICloudMayHoldSessions() } // a zone or sync from before the flag
        // Upload-again requests a killed launch left before sync saved them.
        Task { await markSessionsForReupload([]) }
    }

    @ObservationIgnored private let didBootSyncState = OSAllocatedUnfairLock(initialState: false)

    /// Wipe local sync state (uploaded set, pending queue, change tokens,
    /// the session and settings zone flags, the listing memory). Called by
    /// the user-initiated "Delete All My Data" Settings action, and when sync
    /// stops for another account or deleted iCloud data
    /// (`CloudAccountGuard.stopSync`). Local bookkeeping only — remote
    /// CloudKit records are removed by `deleteAllRemoteData()`, which calls
    /// this on success (the purge flow also calls it directly so local state
    /// resets even when the remote deletion fails).
    func resetLocalSyncState() {
        state.resetAll()
        zoneCreated = false
        missingFromLastListing = []
        settingsSync.forgetZone()
        lastSyncDate = nil
        syncState = .idle
    }

    /// Checks the signed-in account; built on each access.
    var accountGuard: CloudAccountGuard {
        CloudAccountGuard(manager: self)
    }

    /// Whether any sync bookkeeping is held, which an unrecorded account
    /// cannot be assumed to own (`CloudAccountIdentity.verdict`): uploaded
    /// sessions, a created zone or a completed sync. The upload queue is not
    /// counted: it fills while sync is off (re-upload requests after
    /// migrations, folds and edits) and says nothing about any account.
    var hasAccountBookkeeping: Bool {
        !state.uploadedSessionIds.isEmpty || state.uploadedSetUnknown || zoneCreated || lastSyncDate != nil
    }

    /// Show why sync stopped or paused (another account, deleted iCloud
    /// data, no usable account): as the sync state Settings reads, and as the
    /// permanent-error line, so the reason stays on screen. Ends any sync the
    /// stuck-sync timer was watching.
    func showSyncStopped(_ message: String) {
        syncState = .error(message)
        lastPermanentErrorMessage = message
        syncingStartedAt = nil
    }

    /// Clear the not-signed-in line wherever it shows, matched in any
    /// language the app ships (`CloudSyncMessages.isNotSignedIn`). Any other
    /// error is not about the account and stays until a sync clears it.
    func clearNotSignedInError() {
        if case let .error(message) = syncState, CloudSyncMessages.isNotSignedIn(message) { syncState = .idle }
        if CloudSyncMessages.isNotSignedIn(lastPermanentErrorMessage) { lastPermanentErrorMessage = nil }
    }

    /// Reacts to `.CKAccountChanged`; built on each access.
    var accountChange: CloudAccountChangeHandler {
        CloudAccountChangeHandler(manager: self)
    }

    // MARK: - Subsystems

    /// The deletion subsystem, built on each access; it holds no state of its own.
    var deletion: CloudDeletionCoordinator {
        CloudDeletionCoordinator(manager: self)
    }

    /// Rewrites earlier uploads without their Apple Health readings, built on
    /// each access; its list lives in UserDefaults.
    var healthScrub: CloudHealthScrubCoordinator {
        CloudHealthScrubCoordinator(manager: self)
    }

    /// The pull subsystem, built on each access; it holds no state of its own.
    var pull: CloudPullCoordinator {
        CloudPullCoordinator(manager: self)
    }

    /// Restores from the Trash that must outrank an iCloud tombstone.
    var trashRestore: TrashRestoreCoordinator {
        TrashRestoreCoordinator(manager: self)
    }

    /// Mark the CloudKit container as unavailable for the rest of this
    /// app launch. The next launch re-evaluates, so a schema promoted in the
    /// meantime is picked up then. The message says only what the user can
    /// see and do; the CloudKit reason goes to the log.
    func flagSchemaUnavailable(reason: String) {
        guard !schemaUnavailable else { return }
        schemaUnavailable = true
        lastPermanentErrorMessage = String(
            localized: "iCloud sync is paused for now. It will try again the next time the app starts.",
            bundle: LanguageManager.appBundle
        )
        syncState = .error(lastPermanentErrorMessage ?? reason)
        debugLog("[CloudKit] Schema unavailable — pausing sync for this app launch. CK error: \(reason)", level: .error)
    }

    static func resolveSyncStateURL() -> URL {
        let fm = FileManager.default
        if let containerURL = fm.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupIdentifier) {
            return containerURL.appendingPathComponent(AppConfig.archiveDirectoryName).appendingPathComponent("sync_state.json")
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            return docs.appendingPathComponent(AppConfig.archiveDirectoryName).appendingPathComponent("sync_state.json")
        }
        return fm.temporaryDirectory.appendingPathComponent("sync_state.json")
    }

    /// Pick up local-migration signals (e.g. `relinkSameNightSessions` has
    /// rewritten session files in place — their CloudKit copies are now stale
    /// and must be cleared from the uploaded-set so the next sync pushes the
    /// fixed versions).
    /// Kept in `observers` with the account-change observer, so a manager
    /// that goes away (a test's, a preview's) takes its registration with it.
    private func observeReuploadSignals() {
        observers.add(NotificationCenter.default.addObserver(
            forName: .flowRecoveryArchiveSessionsNeedReupload,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let ids = note.userInfo?["sessionIds"] as? Set<UUID> else { return }
            Task { [weak self] in await self?.markSessionsForReupload(ids) }
        })
    }

    /// Runs the launch's sync, under the same interval and consent, once an
    /// index that held it back reads (`SessionArchive.reloadIndexAfterUnlock`).
    private func observeArchiveIndexLoaded() {
        observers.add(NotificationCenter.default.addObserver(
            forName: .flowRecoveryArchiveIndexLoaded,
            object: archive,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.syncAfterIndexLoaded() }
        })
    }

    /// The launch's sync, when uploads are allowed.
    private func syncAfterIndexLoaded() async {
        guard cloudUploadsAllowed else { return }
        await performFullSyncIfNeeded(minInterval: CloudSyncConstants.launchFullSyncMinInterval)
    }

    /// Full syncs admitted past `fullSyncSkipReason` and not yet finished,
    /// waiting in the serializer included. `syncState` turns `.syncing` only
    /// inside the body, so without this two calls arriving together both
    /// passed the "already syncing" check and ran two full syncs back to back.
    @ObservationIgnored var fullSyncsAdmitted = 0
}

// MARK: - Live Backup (Delegated)

extension CloudKitSyncManager {
    func uploadLiveBackup(sessionId: UUID, points: [RRPoint], recordingStart: Date, deviceId: String?, force: Bool = false) async {
        await liveBackup.upload(sessionId: sessionId, points: points, recordingStart: recordingStart, deviceId: deviceId, force: force)
    }

    func deleteLiveBackup(sessionId: UUID) async {
        await liveBackup.delete(sessionId: sessionId)
    }

    /// Sessions whose live backup in iCloud this device uploaded
    /// (`CloudKitLiveBackupManager.uploadedHereIds`).
    var liveBackupsUploadedHere: Set<UUID> {
        liveBackup.uploadedHereIds
    }

    /// iCloud's live backups; nil when sync is off, throws when iCloud
    /// could not be read (`CloudKitLiveBackupManager.fetchAll`).
    func fetchLiveBackups() async throws -> [LiveBackupSummary]? {
        try await liveBackup.fetchAll()
    }
}
