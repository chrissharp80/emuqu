import Foundation

// Whether iCloud may hold the sessions this device sent, and the marks that
// set and clear it.

extension CloudKitSyncManager {
    /// Whether iCloud may hold sessions this device sent, in the account it
    /// sent them to: true from the zone's creation or a completed sync, kept
    /// through `resetLocalSyncState` (a stop for another account resets the
    /// per-account bookkeeping, not what the first account holds), and false
    /// again only once the zone is known gone (`forgetICloudSessions`). A
    /// session deleted forever keeps its deletion mark while this holds and
    /// iCloud has not confirmed the deletion
    /// (`CloudDeletionCoordinator.tombstoneIsSettled`).
    var iCloudMayHoldSessions: Bool {
        UserDefaults.standard.bool(forKey: UserDefaultsKeys.cloudKitMayHoldSessions) || zoneCreated || lastSyncDate != nil
    }

    /// The zone was created, so iCloud may now hold this device's sessions.
    func noteZoneCreated() {
        zoneCreated = true
        noteICloudMayHoldSessions()
    }

    func noteICloudMayHoldSessions() {
        UserDefaults.standard.set(true, forKey: UserDefaultsKeys.cloudKitMayHoldSessions)
    }

    /// Whether the 90-day Trash expiry may delete sessions for good now: iCloud
    /// Sync is off, iCloud holds nothing from this device, or a pull has read
    /// iCloud to its end with no error during this launch
    /// (`pullCompletedThisLaunch`). Another device may have restored a
    /// session from its Trash, and only a pull brings that restore here
    /// (`TrashRestoreCoordinator`); deleted for good first, the session is
    /// remembered as deleted forever and the restore is never taken in. The
    /// expiry waits for that pull (`TrashExpiryTrigger`), and leaves the
    /// records it could not read (`unreadThisLaunch`).
    var mayExpireTrash: Bool {
        Self.mayExpireTrash(
            syncEnabled: settingsManager.settings.iCloudSyncEnabled,
            iCloudMayHoldSessions: iCloudMayHoldSessions,
            pullCompletedThisLaunch: state.pullCompletedThisLaunch
        )
    }

    /// A pull read iCloud to its end with no error, leaving `unread` (records
    /// it could not read without an error, `CloudPullCoordinator.notePullRead`):
    /// noted for this launch, the latest pull's unread ids replacing the
    /// last, and announced (`cloudKitPullRead`) for the Trash expiry waiting
    /// on it, whichever sync made the pull.
    func notePullRead(leavingUnread unread: Set<UUID>) {
        state.pullCompletedThisLaunch = true
        state.unreadThisLaunch = unread
        NotificationCenter.default.post(name: .cloudKitPullRead, object: self)
    }

    /// `mayExpireTrash`'s rule.
    nonisolated static func mayExpireTrash(syncEnabled: Bool, iCloudMayHoldSessions: Bool, pullCompletedThisLaunch: Bool) -> Bool {
        !syncEnabled || !iCloudMayHoldSessions || pullCompletedThisLaunch
    }

    /// The app's zone is known gone: Delete All My Data removed it, or a sync
    /// found it deleted. Nothing this device sent is left in iCloud.
    func forgetICloudSessions() {
        UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.cloudKitMayHoldSessions)
    }
}

extension Notification.Name {
    /// Posted on the main actor by `CloudKitSyncManager.notePullRead`, with
    /// the manager as its object.
    static let cloudKitPullRead = Notification.Name("cloudKitPullRead")
}
