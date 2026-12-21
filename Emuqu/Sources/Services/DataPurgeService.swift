import Foundation

/// Fans out a "Delete All My Data" request across every store the app writes
/// to: remote CloudKit records (the app's private-DB zones), local archive,
/// raw RR backups, CloudKit sync state (local), Keychain API keys, AI
/// conversation/facts stores, and the disclaimer-acceptance flag.
///
/// Notes:
/// - Remote deletion (GDPR Art. 17 / App Store): the purge
///   awaits `CloudKitSyncManager.deleteAllRemoteData()`, which deletes
///   the app's custom CloudKit zones ("HRVSessions" — sessions + live
///   backups — and "UserSettings") from the user's private database. It can
///   fail offline or signed-out of iCloud; the local wipe proceeds anyway
///   (the user asked for deletion regardless) and the report tells the user
///   to run the purge again with connectivity to clear iCloud. Signed into an
///   iCloud account other than the one this device used, it deletes nothing
///   and the report tells the user to sign into that account and run it
///   again, or to remove the app's data from that account's iCloud storage.
/// - HealthKit samples written by the app are not deleted automatically. The
///   user can remove them in the Health app (picture → Privacy → Apps and Services → Emuqu).
///
/// The purge's order, its refusals and its report are here; the steps are in
/// `+Remote`, `+ContainerSweep`, `+Defaults`, `+LocalStores` and `+ReadBack`,
/// and the services it reaches in `+Stores`.
@MainActor
enum DataPurgeService {
    /// Where a purge sweeps files and preferences. `.device` is this app's
    /// own containers and suites. Tests pass temporary ones, so running them
    /// does not wipe the test host's files and preferences.
    @MainActor
    struct PurgeScope {
        /// The App Group container: the archive, the raw backups and the
        /// stores shared with the watch app.
        let appGroupContainer: URL?
        /// Application Support, Documents, Caches and tmp.
        let sandboxRoots: [URL]
        /// The preference suites, with an error for each that cannot be opened.
        let defaultsDomains: @MainActor (inout [String]) -> [(name: String, store: UserDefaults)]

        /// tmp is included: exports are written there before the share sheet
        /// (chat transcripts, GPX/TCX/CSV with precise GPS, PDF reports, the
        /// debug log).
        static var device: PurgeScope {
            let fileManager = FileManager.default
            let sandbox = [FileManager.SearchPathDirectory.applicationSupportDirectory, .documentDirectory, .cachesDirectory]
                .compactMap { fileManager.urls(for: $0, in: .userDomainMask).first }
            return PurgeScope(
                appGroupContainer: fileManager.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupIdentifier),
                sandboxRoots: sandbox + [fileManager.temporaryDirectory],
                defaultsDomains: { errors in deviceDefaultsDomains(errors: &errors) }
            )
        }
    }

    /// What the remote step did (`CloudDeletionCoordinator.deleteAllRemoteData`).
    typealias RemoteOutcome = CloudDeletionCoordinator.RemoteDeletionOutcome

    struct Report {
        let remote: RemoteOutcome
        let archiveDeleted: Bool
        let backupsDeleted: Bool
        let cloudSyncStateReset: Bool
        let keychainCleared: Bool
        let conversationsCleared: Bool
        let userFactsCleared: Bool
        let disclaimerReset: Bool
        /// The settings file read back after the reset holds the fresh-install
        /// profile (age, body weight, heart-rate markers, FTP, sleep schedule).
        let profileReset: Bool
        let assistantDisclaimerReset: Bool
        let debugLogCleared: Bool
        let crashLogsCleared: Bool
        let unitsPreferenceReset: Bool
        let breadcrumbsCleared: Bool
        /// How many top-level files/directories the container sweep removed.
        /// The sweep runs before the named steps, so this counts their stores
        /// too (the archive, raw backups, breadcrumbs, the debug log …) and is
        /// non-zero for anyone with data; it is not a count of stores that no
        /// named step owns.
        let residualFilesRemoved: Int
        /// The same figure for `UserDefaults` keys. The container sweep covers
        /// only files; preferences are a separate storage class and were the
        /// half of "delete everything" nothing swept.
        let residualDefaultsRemoved: Int
        let errors: [String]

        /// The app's iCloud zones were deleted.
        var remoteDeleted: Bool { remote == .deleted }

        var summary: String {
            (outcomeLines + errorLines + Self.footerLines).joined(separator: "\n")
        }

        /// What each step did, then the restart and Apple Health notes: the
        /// result as the page shows it in ordinary text.
        var outcomeText: String {
            (outcomeLines + Self.footerLines).joined(separator: "\n")
        }

        /// The steps that failed, one per line; nil when every step succeeded.
        var problemText: String? {
            errors.isEmpty ? nil : errors.map { "- \($0)" }.joined(separator: "\n")
        }

        /// One line per step, in the app's language: "<step>: <outcome>".
        private var outcomeLines: [String] {
            let b = LanguageManager.appBundle
            return [remoteLine] + stepLines(b) + [
                String(localized: "Everything else on disk: \(residualFilesRemoved) item(s) removed by the container sweep", bundle: b),
                String(localized: "Everything else in app preferences: \(residualDefaultsRemoved) key(s) removed", bundle: b)
            ]
        }

        private var remoteLine: String {
            let b = LanguageManager.appBundle
            let outcome = switch remote {
            case .deleted: String(localized: "deleted (sessions, live backups, settings backup)", bundle: b)
            case .differentAccount: String(localized: "NOT deleted — this device is signed into a different iCloud account; sign into the one it used for Emuqu and run this again", bundle: b)
            case .failed: String(localized: "NOT deleted — run this again with internet + iCloud signed in", bundle: b)
            }
            return Self.line(String(localized: "iCloud records", bundle: b), outcome)
        }

        private func stepLines(_ b: Bundle) -> [String] {
            let (removed, cleared, reset) = (Outcome.removed, Outcome.cleared, Outcome.reset)
            return [
                Self.step(String(localized: "Local sessions", bundle: b), archiveDeleted, removed),
                Self.step(String(localized: "Raw backups", bundle: b), backupsDeleted, removed),
                Self.step(String(localized: "iCloud sync state", bundle: b), cloudSyncStateReset, reset),
                Self.step(String(localized: "AI provider keys", bundle: b), keychainCleared, removed),
                Self.step(String(localized: "AI conversation history", bundle: b), conversationsCleared, cleared),
                Self.step(String(localized: "AI memory facts", bundle: b), userFactsCleared, cleared),
                Self.step(String(localized: "Profile", bundle: b), profileReset, reset),
                Self.step(String(localized: "Disclaimer acceptance", bundle: b), disclaimerReset, reset),
                Self.step(String(localized: "AI assistant disclaimer", bundle: b), assistantDisclaimerReset, reset),
                Self.step(String(localized: "Debug log", bundle: b), debugLogCleared, cleared),
                Self.step(String(localized: "Crash logs", bundle: b), crashLogsCleared, cleared),
                Self.step(String(localized: "Units preference", bundle: b), unitsPreferenceReset, reset),
                Self.step(String(localized: "Get Me Back trails (GPS breadcrumbs)", bundle: b), breadcrumbsCleared, removed)
            ]
        }

        /// What a step that succeeded did.
        private enum Outcome {
            case removed, cleared, reset

            var text: String {
                let b = LanguageManager.appBundle
                return switch self {
                case .removed: String(localized: "removed", bundle: b, comment: "Delete All My Data step outcome")
                case .cleared: String(localized: "cleared", bundle: b, comment: "Delete All My Data step outcome")
                case .reset: String(localized: "reset", bundle: b, comment: "Delete All My Data step outcome")
                }
            }
        }

        private static func step(_ label: String, _ succeeded: Bool, _ outcome: Outcome) -> String {
            let status = succeeded
                ? outcome.text
                : String(localized: "ERROR", bundle: LanguageManager.appBundle, comment: "Delete All My Data step outcome")
            return line(label, status)
        }

        private static func line(_ label: String, _ status: String) -> String {
            String(localized: "\(label): \(status)", bundle: LanguageManager.appBundle)
        }

        private var errorLines: [String] {
            errors.isEmpty ? [] : ["", String(localized: "Errors:", bundle: LanguageManager.appBundle)] + errors.map { "- \($0)" }
        }

        private static var footerLines: [String] {
            let bundle = LanguageManager.appBundle
            return [
                "",
                String(localized: "Close Emuqu and open it again to start from the beginning.", bundle: bundle),
                "",
                String(localized: "Note: Apple Health samples written by this app are NOT removed automatically — remove them in the Health app: tap your picture, then Privacy, then Apps and Services, then Emuqu.", bundle: bundle)
            ]
        }
    }

    /// Why a purge did not run, or stopped before the local wipe.
    enum Refusal: Error, LocalizedError {
        /// A recording is under way, or a reading is waiting to be accepted
        /// (see `isRecordingInProgress`). Nothing was deleted.
        case recordingInProgress
        /// A recording started while the iCloud copy was being deleted. iCloud
        /// sync was already off and the remote deletion had run, but nothing on
        /// this device was deleted: the recording would have written its beats
        /// back into the emptied backups.
        case recordingStartedDuringDelete

        var errorDescription: String? {
            switch self {
            case .recordingInProgress:
                String(localized: "Stop the recording in progress, or accept or discard the reading that is waiting for review, first. Otherwise its data would be saved again after the delete.", bundle: LanguageManager.appBundle)
            case .recordingStartedDuringDelete:
                String(localized: "A recording started while your data was being deleted, so nothing on this device was deleted. iCloud sync is now off. Stop the recording, then run Delete All My Data again.", bundle: LanguageManager.appBundle)
            }
        }
    }

    /// Whether a recording is under way: a quick reading, an overnight
    /// stream (also while it is paused or its stopped night is being
    /// analysed), a recording on the strap, or a workout (also while it is
    /// paused or being finalised). A purge while one runs is undone by it:
    /// the recording still holds its beats in memory and writes them back to
    /// the emptied backups, and its session is archived when it stops. A
    /// reading waiting for the user to accept or discard it counts too:
    /// accepting it after the purge would archive the pre-purge session.
    static func isRecordingInProgress(collector: RRCollector?, workout: WorkoutRecorder?) -> Bool {
        if let collector, collectorIsRecording(collector) { return true }
        if let workout, workoutIsRecording(workout) { return true }
        return false
    }

    private static func collectorIsRecording(_ collector: RRCollector) -> Bool {
        if collector.sessionState.isCollecting || collector.streamingLifecycle.isOvernightStreaming || collector.streamingLifecycle.isPaused
            || collector.deviceStatus.isRecordingOnDevice || collector.sessionState.needsAcceptance {
            return true
        }
        return switch collector.sessionState.recordingPhase {
        case .streaming, .overnightStreaming, .deviceRecording, .paused, .analyzing, .awaitingAcceptance: true
        case .idle: false
        }
    }

    /// `.recording` covers a paused workout too: pausing keeps the phase.
    private static func workoutIsRecording(_ workout: WorkoutRecorder) -> Bool {
        switch workout.lifecycle.phase {
        case .recording, .finalizing: true
        case .idle, .finished, .failed: false
        }
    }

    /// The running app's answer: its recording collector and workout
    /// recorder, held by `collectorBox` and `recorderBox`.
    private static func appIsRecording(stores: Stores) -> Bool {
        isRecordingInProgress(collector: stores.collectorBox().collector, workout: stores.recorderBox().recorder)
    }

    /// Executes the full purge. Best-effort: each step runs independently and
    /// failures are collected into the report rather than aborting the rest.
    /// Async because the remote CloudKit deletion is awaited (it's serialized
    /// behind any in-flight sync, so it can take a few seconds).
    ///
    /// Throws `Refusal.recordingInProgress`, before deleting anything, while
    /// a recording is under way. `recordingInProgress` answers that: nil
    /// asks `isRecordingInProgress` about the running collector
    /// (`Stores.collectorBox`) and the app's workout recorder
    /// (`appIsRecording`); tests pass their own answer. It is asked again
    /// once the remote deletion has returned: a recording started during that
    /// wait throws `Refusal.recordingStartedDuringDelete` and the device is
    /// not wiped.
    ///
    /// The whole purge holds `PurgeGate`: it first waits for the archive
    /// writes already under way to finish, and from then on every archive
    /// write (a rescore, an acceptance, a CloudKit pull, a migration) and
    /// every CloudKit upload or full sync is refused until it returns. iCloud
    /// sync is switched off before the remote deletion starts, so a sync
    /// queued behind that deletion finds it off and does not upload the
    /// archive back into the emptied iCloud.
    ///
    /// `stores` are the services every step beyond the named ones clears or
    /// reads back; production passes the composition root's
    /// (`AppDependencies.purgeStores`), tests their own.
    ///
    /// `deleteRemote` is a test seam: unit tests inject a stub so the suite
    /// never fires a REAL zone deletion against whatever iCloud account the
    /// simulator happens to be signed into. Production callers leave it nil,
    /// which routes to `cloudSync.deleteAllRemoteData()`; a stub's false is
    /// `.failed`. `remoteDeletion` is the same seam returning the outcome
    /// itself, and is used when given. `scope` is the
    /// other one: production leaves it `.device`; tests sweep temporary
    /// directories and a throwaway preference suite. `baselineTracker` is a
    /// third: nil resets the running collector's tracker
    /// (`Stores.collectorBox`), and tests pass one on a temporary file.
    ///
    /// The sweep runs FIRST, before the named steps. Those steps recreate
    /// the empty archive/backup directories and rewrite settings from live
    /// in-memory state; sweeping afterwards would delete what they had just
    /// put back.
    static func purgeAllUserData(
        archive: SessionArchive,
        rawBackup: RawRRBackup,
        cloudSync: CloudKitSyncManager,
        settingsManager: SettingsManager,
        stores: Stores,
        baselineTracker: BaselineTracker? = nil,
        recordingInProgress: (@MainActor () -> Bool)? = nil,
        deleteRemote: (() async -> Bool)? = nil,
        remoteDeletion: (() async -> RemoteOutcome)? = nil,
        scope: PurgeScope = .device
    ) async throws(Refusal) -> Report {
        let isRecording: @MainActor () -> Bool = { recordingInProgress?() ?? appIsRecording(stores: stores) }
        guard !isRecording() else { throw Refusal.recordingInProgress }
        await PurgeGate.beginPurge()
        defer { PurgeGate.endPurge() }
        settingsManager.settings.iCloudSyncEnabled = false
        var errors: [String] = []
        let remote = await purgeRemote(cloudSync: cloudSync, deleteRemote: remoteStub(remoteDeletion, orBool: deleteRemote), errors: &errors)
        guard !isRecording() else { throw Refusal.recordingStartedDuringDelete }
        let sweptFiles = sweepAndForget(archive: archive, rawBackup: rawBackup, scope: scope, liveSettingsFile: settingsManager.settingsURL, errors: &errors)
        let sweptDefaults = sweepAllDefaults(scope: scope, errors: &errors)
        let directories = purgeDirectories(settingsManager: settingsManager, cloudSync: cloudSync, stores: stores, scope: scope, errors: &errors)
        resetBaseline(baselineTracker ?? stores.collectorBox().collector?.baselineTracker)
        let fallible = purgeFallibleStores(stores.device, errors: &errors)
        let profileReset = readBackProfile(settingsManager: settingsManager, errors: &errors)
        let left = readBackClearedStores(settingsManager: settingsManager, cloudSync: cloudSync, stores: stores)
        return report(
            remote: remote, swept: (sweptFiles, sweptDefaults), directories: directories,
            steps: (fallible, profileReset, left), errors: errors
        )
    }

    /// The page's report from what each step returned.
    private static func report(
        remote: RemoteOutcome, swept: (files: Int, defaults: Int),
        directories: (archive: Bool, backups: Bool, keychainCleared: Bool),
        steps: (fallible: FallibleSteps, profileReset: Bool, left: ReadBack), errors: [String]
    ) -> Report {
        let left = steps.left
        return Report(
            remote: remote, archiveDeleted: directories.archive,
            backupsDeleted: directories.backups, cloudSyncStateReset: left.cloudSyncStateReset,
            keychainCleared: directories.keychainCleared, conversationsCleared: left.conversationsCleared,
            userFactsCleared: left.userFactsCleared, disclaimerReset: left.disclaimerReset,
            profileReset: steps.profileReset, assistantDisclaimerReset: left.assistantDisclaimerReset,
            debugLogCleared: steps.fallible.debugLogCleared, crashLogsCleared: steps.fallible.crashLogsCleared,
            unitsPreferenceReset: left.unitsPreferenceReset, breadcrumbsCleared: left.breadcrumbsCleared,
            residualFilesRemoved: swept.files, residualDefaultsRemoved: swept.defaults, errors: errors
        )
    }
}
