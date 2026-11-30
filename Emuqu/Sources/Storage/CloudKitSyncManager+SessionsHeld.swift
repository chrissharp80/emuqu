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

    /// The app's zone is known gone: Delete All My Data removed it, or a sync
    /// found it deleted. Nothing this device sent is left in iCloud.
    func forgetICloudSessions() {
        UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.cloudKitMayHoldSessions)
    }
}
