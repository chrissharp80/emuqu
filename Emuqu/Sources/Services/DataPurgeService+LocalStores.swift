// The named local steps: the archive and backup directories recreated empty, and
// each store the sweep cannot reach (Keychain, in-memory caches, notifications, logs,
// Health caches, the baseline) cleared or reset.

import Foundation

@MainActor
extension DataPurgeService {
    /// Deletes and recreates one App Group directory. Returns whether the
    /// wipe succeeded, appending a user-facing reason to `errors` when not.
    ///
    /// Shared by steps 1 and 2 of `purgeAllUserData`, which are otherwise
    /// the same 15-line block twice.
    ///
    /// `reportMissingContainer` preserves an asymmetry that is easy to
    /// "tidy away" into a behaviour change: the
    /// archive step reports an unavailable App Group container as an error,
    /// the backups step silently returns false. `Report.errors` is surfaced
    /// to the user and asserted by `DataPurgeServiceTests`, so the two steps
    /// keep their existing voices rather than being unified.
    private static func resetAppGroupDirectory(
        named name: String,
        in container: URL?,
        label: String,
        reportMissingContainer: Bool,
        errors: inout [String]
    ) -> Bool {
        let fm = FileManager.default
        guard let containerURL = container else {
            if reportMissingContainer {
                errors.append(String(localized: "\(label): app group container unavailable", bundle: LanguageManager.appBundle))
            }
            return false
        }
        let dir = containerURL.appendingPathComponent(name)
        do {
            if fm.fileExists(atPath: dir.path) {
                try fm.removeItem(at: dir)
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return true
        } catch {
            errors.append("\(label): \(error.localizedDescription)")
            return false
        }
    }

    /// The personal baseline (up to 90 nights of HRV and heart rate) is held
    /// in memory by the collector's tracker for the life of the process. Its
    /// file went with the sweep, but the next night's `update` would have
    /// written every remembered night back, so the tracker itself is reset;
    /// `reset()` saves the empty baseline. No tracker (no collector, as in a
    /// preview): nothing is held in memory.
    static func resetBaseline(_ tracker: BaselineTracker?) {
        tracker?.reset()
    }

    /// Reset the two archive directories and then every non-file store the
    /// sweep cannot reach — UserDefaults keys, the Keychain, in-memory caches.
    static func purgeDirectories(
        settingsManager: SettingsManager,
        cloudSync: CloudKitSyncManager,
        stores: Stores,
        scope: PurgeScope,
        errors: inout [String]
    ) -> (archive: Bool, backups: Bool, keychainCleared: Bool) {
        let archive = resetAppGroupDirectory(
            named: AppConfig.archiveDirectoryName, in: scope.appGroupContainer,
            label: String(localized: "Local sessions", bundle: LanguageManager.appBundle),
            reportMissingContainer: true, errors: &errors
        )
        let backups = resetAppGroupDirectory(
            named: AppConfig.backupDirectoryName, in: scope.appGroupContainer,
            label: String(localized: "Raw backups", bundle: LanguageManager.appBundle),
            reportMissingContainer: false, errors: &errors
        )
        let keychainCleared = purgeLocalStores(cloudSync: cloudSync, settingsManager: settingsManager, stores: stores)
        cancelMorningNotifications(stores.device.morningNotificationScheduler)
        purgeHealthCaches(stores, errors: &errors)
        clearWebResponseCache()
        return (archive, backups, keychainCleared)
    }

    /// The purge steps that can individually fail and be reported as such.
    struct FallibleSteps {
        let debugLogCleared: Bool
        let crashLogsCleared: Bool
    }

    static func purgeFallibleStores(_ device: Stores.Device, errors: inout [String]) -> FallibleSteps {
        let debugLogCleared = purgeDebugLog(device.debugLogger, errors: &errors)
        let crashLogsCleared = purgeCrashLogs(device.crashLogManager, errors: &errors)
        // The archive and raw backups are gone, so any pending re-encryption
        // entries point at files that no longer exist.
        PendingEncryptionLedger.clearAll()
        return FallibleSteps(debugLogCleared: debugLogCleared, crashLogsCleared: crashLogsCleared)
    }

    /// Every local store that erases without reporting failure.
    ///
    /// Workout GPS-track backups (WorkoutBackup/) are a separate directory
    /// from the RR backups and are not cleared with them. They hold raw GPS
    /// tracks (precise location), so a full wipe must clear them too —
    /// otherwise location data survived "Delete All My Data" (GDPR/CCPA
    /// erasure gap).
    ///
    /// CloudKit local sync state is already reset by `deleteAllRemoteData`
    /// when the remote wipe succeeded; calling again is an idempotent no-op,
    /// and it's the only reset when the remote deletion failed.
    ///
    /// The disclaimer flag lives on SettingsManager (UserDefaults-backed), not
    /// on the Codable settings struct, because it must be device-local. The AI
    /// assistant's separate flag lives under a different UserDefaults key
    /// because the AI view model owns its own acceptance gate; clearing the
    /// main disclaimer alone left users in the inconsistent "agreed to AI, did
    /// not re-agree to Health" state.
    ///
    /// Units preference lived under `UserDefaults["fitness.unitsPreference"]`
    /// rather than the Codable settings struct; resetting it brings it back to
    /// `.auto`, which matches a fresh install.
    ///
    /// Get Me Back GPS breadcrumb trails — the active trail
    /// (`Breadcrumbs/active.json`) AND the archived trails
    /// (`Breadcrumbs/archive.json`), which include auto-imported workout
    /// tracks. These hold precise location history and are NOT covered by the
    /// archive/backup wipes; skipping them leaves the full breadcrumb history
    /// on disk after "Delete All My Data" (GDPR/CCPA erasure gap).
    ///
    /// iCloud sync is left OFF, not at the fresh-install default of on. The
    /// user has just asked for their iCloud copy to be deleted; defaulting sync
    /// back on would start rebuilding it as soon as they finished onboarding
    /// again, unless they noticed the pre-set toggle. Onboarding's backup page
    /// shows the switch off, and turning it on there is their choice. (The
    /// purge already turned it off before the remote deletion; the reset to
    /// defaults would turn it back on.)
    private static func purgeLocalStores(cloudSync: CloudKitSyncManager, settingsManager: SettingsManager, stores: Stores) -> Bool {
        stores.device.workoutTrackBackup().purgeAll()
        cloudSync.resetLocalSyncState()
        let keychainCleared = stores.assistant.apiKeyStore().removeAllKeys()
        // The view model too, not only its store: the turns on screen stayed in
        // memory, and the next message saved the whole old chat back to disk.
        stores.assistant.assistantViewModel().clearConversation()
        stores.assistant.conversationStore().clear()
        stores.assistant.userFactsStore().clear()
        // Not `hasAcceptedDisclaimer = false` alone: that resets one flag
        // and leaves the whole biometric profile (age, body weight, resting
        // HR, max HR, LTHR, FTP, sleep schedule) in place through an erasure
        // request.
        settingsManager.resetToDefaults()
        settingsManager.settings.iCloudSyncEnabled = false
        UserDefaults.standard.removeObject(forKey: AssistantViewModel.disclaimerKey)
        UnitsPreferenceStore.current = .auto
        stores.location.breadcrumbStore().clear()
        stores.location.breadcrumbStore().eraseArchive()
        forgetInMemoryStores(stores)
        return keychainCleared
    }

    /// Earlier builds sent coordinate-bearing GETs (weather, elevation, roads)
    /// through the shared session, whose disk cache kept each request URL.
    private static func clearWebResponseCache() {
        URLCache.shared.removeAllCachedResponses()
    }

    /// Resetting the settings turns the daily report off, but the repeating request
    /// iOS holds stays scheduled until it is removed, and a delivered
    /// morning push can still show a score on the lock screen.
    private static func cancelMorningNotifications(_ scheduler: @MainActor () -> MorningNotificationScheduler) {
        scheduler().cancelAll(includingDelivered: true)
    }

    /// Their files went with the sweep; without this the routes, contacts,
    /// to-dos, the Get Me Back trail, the prefetched facts (last HRV, sleep,
    /// workout, location) and the cached location stayed in memory, readable
    /// by the assistant and written back to disk by the next add, rename or
    /// fix. The road context (street and postcode), the weather snapshot and
    /// the nearby-places cache hold the precise location too, each with the
    /// coordinate it was looked up for, and are memory-only; they are dropped
    /// with it. The engaged turn-by-turn route (destination name and coordinate)
    /// is memory-only and is dropped too, so the voice coach stops using it.
    /// The display cache (dashboard and fitness snapshots) and the training
    /// load cache (current metrics and the 400-day series) go the same way:
    /// each rewrote its pre-purge snapshot on its next persist.
    private static func forgetInMemoryStores(_ stores: Stores) {
        let location = stores.location
        location.activeRouteSession().disengage()
        location.savedRouteStore().forgetAfterPurge()
        location.breadcrumbRecorder().forgetAfterPurge()
        location.ambientLocationService().forgetAfterPurge()
        location.roadGeocodingService().forgetAfterPurge()
        location.weatherService().forgetAfterPurge()
        location.surroundingsPOIService().forgetAfterPurge()
        stores.device.emailContactStore().forgetAfterPurge()
        stores.assistant.assistantArtifactStore().forgetAfterPurge()
        stores.device.uiStateCache().forgetAfterPurge()
        stores.device.trainingMetricsCache().forgetAfterPurge()
        forgetAssistantAgreements(stores.assistant)
    }

    /// The defaults behind these are swept, but both are also held in memory
    /// for the life of the process, so until the app restarted a re-added key
    /// sent data with no consent sheet and voice chat started with no
    /// disclaimer.
    private static func forgetAssistantAgreements(_ assistant: Stores.Assistant) {
        for provider in ProviderConsentTracker.providersRequiringConsent {
            assistant.providerConsentTracker().revoke(provider)
        }
        assistant.assistantViewModel().hasAcceptedDisclaimer = false
    }

    /// `DebugLogger.clear()` empties the logger's
    /// memory and queues removal of its file. The container sweep already
    /// removed the file that existed before the purge, but the logger keeps
    /// writing while the purge runs, and neither the sweep's count nor the
    /// logger's own removal says whether that re-created log is gone. This
    /// synchronous removal of whatever is left at the logger's path
    /// (`DebugLogger.logFileLocation`, and the older top-level one) is what
    /// the "Debug log" line reports.
    private static func purgeDebugLog(_ logger: @MainActor () -> DebugLogger, errors: inout [String]) -> Bool {
        logger().clear()
        let fm = FileManager.default
        for path in [DebugLogger.logFileLocation, DebugLogger.legacyLogFileLocation] where fm.fileExists(atPath: path.path) {
            do {
                try fm.removeItem(at: path)
            } catch {
                errors.append(String(localized: "Debug log: \(error.localizedDescription)", bundle: LanguageManager.appBundle))
                return false
            }
        }
        return true
    }

    /// Crash logs (current + previous boot).
    private static func purgeCrashLogs(_ crashLogs: @MainActor () -> CrashLogManager, errors: inout [String]) -> Bool {
        do {
            try crashLogs().clearAll()
            return true
        } catch {
            errors.append(String(localized: "Crash logs: \(error.localizedDescription)", bundle: LanguageManager.appBundle))
            return false
        }
    }

    /// Heat-acclimation persisted state includes the representative GPS
    /// coordinate (precise location). These UserDefaults keys must not
    /// survive erasure; right-to-be-forgotten requires precise location to go
    /// too. `clear()` also drops the in-memory readout and cancels a refresh
    /// in flight, so neither shows nor writes back the erased readout.
    ///
    /// LLM cache telemetry — in-memory token/turn counters + the rolling
    /// per-provider recent-turn buffer. LLMCacheTelemetry's own doc says it
    /// is reset by this purge; without this call a "Delete All My Data"
    /// leaves the prior session's usage history
    /// sitting in memory. In-memory only (no disk), so low risk; resets to a
    /// clean launch-state. The in-memory LLM request audit is cleared too:
    /// its entries hold the health data sent in each prompt.
    ///
    /// The health-metric baseline caches + the recovery-score feedback log
    /// persist health data (sleep stages, respiratory-rate baseline,
    /// wrist-temperature baseline, and dated recovery scores) OUTSIDE the
    /// archive/backup dirs and the widget/settings keys —
    /// SleepDataCache/Respiratory/WristTemperature live in
    /// UserDefaults.standard, RecoveryScoreFeedbackStore in an App-Group
    /// `Feedback/` JSON file. Same erasure-gap class as the breadcrumb and
    /// widget steps: without these a "Delete All My Data" leaves health data on
    /// device. A feedback log that is there and cannot be removed is reported.
    private static func purgeHealthCaches(_ stores: Stores, errors: inout [String]) {
        stores.device.heatAcclimationCache().clear()
        do {
            try stores.device.vo2MaxCoordinator().clear()
        } catch {
            errors.append(String(localized: "VO2max estimate: \(error.localizedDescription)", bundle: LanguageManager.appBundle))
        }
        stores.assistant.llmCacheTelemetry().reset()
        stores.assistant.llmRequestAudit().clear()
        SleepDataCache.clear()
        FTPAutoEstimator.clearEstimate()
        RespiratoryBaselineCache.clear()
        WristTemperatureBaselineCache.clear()
        do {
            try stores.device.recoveryScoreFeedbackStore().clearAll()
        } catch {
            errors.append(String(localized: "Recovery score feedback: \(error.localizedDescription)", bundle: LanguageManager.appBundle))
        }
    }
}
