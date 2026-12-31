// The container's storage group: the archive, encryption and cloud sync.
// Part of the composition root.

import Foundation
import os
import SwiftUI

/// Persistence and cloud sync.
struct StorageServices: Sendable {
    let overrides: AppDependencies.Overrides

    @MainActor
    var cloudKitSettingsSync: CloudKitSettingsSync {
        if let substitute = overrides.cloudKitSettingsSync { return substitute }
        return CloudKitSettingsSync.shared
    }
    /// The app's sync manager, unless the container substitutes the archive
    /// or the settings: then one built over them, once per container, so a
    /// test's archive is the one its uploads, pulls and deletes act on rather
    /// than the app's (`CloudKitSyncManager.shared` is built over the app's
    /// archive and settings). Its bookkeeping sits beside that archive, never
    /// in the app's sync-state file.
    @MainActor
    var cloudKitSyncManager: CloudKitSyncManager {
        if let substitute = overrides.cloudKitSyncManager { return substitute }
        guard overrides.sessionArchive != nil || overrides.settingsManager != nil else { return CloudKitSyncManager.shared }
        if let derived = overrides.derivedCloudKitSyncManager { return derived }
        let archive = sessionArchive
        let derived = CloudKitSyncManager(
            settingsManager: UtilityServices(overrides: overrides).settingsManager, archive: archive,
            settingsSync: cloudKitSettingsSync, syncStateURL: archive.archiveDirectory.appendingPathComponent("sync_state.json")
        )
        overrides.derivedCloudKitSyncManager = derived
        return derived
    }
    var encryptionManager: EncryptionManager {
        if let substitute = overrides.encryptionManager { return substitute }
        return EncryptionManager.shared
    }
    var sessionArchive: SessionArchive {
        if let substitute = overrides.sessionArchive { return substitute }
        return SessionArchive.shared
    }
    /// Moving a reading to the Trash, from any screen.
    @MainActor
    var sessionDeletion: SessionDeletion {
        SessionDeletion(archive: sessionArchive, cloudKit: cloudKitSyncManager)
    }
    @MainActor
    var uiStateCache: UIStateCache {
        if let substitute = overrides.uiStateCache { return substitute }
        return UIStateCache.shared
    }
    var workoutTrackBackup: WorkoutTrackBackup {
        if let substitute = overrides.workoutTrackBackup { return substitute }
        return WorkoutTrackBackup.shared
    }
}
