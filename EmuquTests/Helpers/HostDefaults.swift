// The app host's own `UserDefaults.standard` keys, set aside for a test.

@testable import Emuqu
import MachO
import XCTest

/// Keys of the app host's own `UserDefaults.standard`, set aside for a test.
///
/// `setAside(_:)` takes the host's value of every key and removes it;
/// `restore()` puts the values back and removes whatever the test left. Call
/// `restore()` from `tearDown`, after the test's own clean-up (teardown
/// blocks run before `tearDown`).
struct HostDefaults {
    /// `PersistedRecordingState`: the atomic record `load()` reads first,
    /// the legacy three it migrates from, and the dismissed-prompt list
    /// `clear()` wipes. A test that clears them and does not put them back
    /// erases the marker of a recording the host was interrupted in, so the
    /// next launch never offers to recover it.
    static let recordingState = [
        UserDefaultsKeys.persistedRecordingState,
        UserDefaultsKeys.activeRecordingStartTime,
        UserDefaultsKeys.activeRecordingSessionId,
        UserDefaultsKeys.activeRecordingSessionType,
        "RRCollector.dismissedInterruptedSessionIds"
    ]

    /// Which iCloud account this device syncs with, last synced with, and why
    /// the app stopped sync (`CloudAccountIdentity`).
    static let cloudAccountIdentity = [
        CloudAccountIdentity.recordedKey,
        CloudAccountIdentity.lastSyncedKey,
        CloudAccountIdentity.stopReasonKey
    ]

    /// The sync bookkeeping `CloudKitSyncManager.resetLocalSyncState()` and
    /// `boot()` keep in standard defaults whichever manager runs them: the
    /// session zone flag, the last-sync stamp, the legacy change token and
    /// the settings zone flag (`CloudKitSettingsSync.zoneCreatedKey`).
    static let cloudSyncBookkeeping = [
        UserDefaultsKeys.cloudKitZoneCreated,
        UserDefaultsKeys.cloudKitMayHoldSessions,
        UserDefaultsKeys.cloudKitLastSyncDate,
        UserDefaultsKeys.cloudKitChangeToken,
        "cloudkit.settingsZoneCreated"
    ]

    private let keys: [String]
    private let values: [String: Any]

    static func setAside(_ keys: [String]) -> HostDefaults {
        let defaults = UserDefaults.standard
        var values: [String: Any] = [:]
        for key in keys {
            if let value = defaults.object(forKey: key) { values[key] = value }
            defaults.removeObject(forKey: key)
        }
        return HostDefaults(keys: keys, values: values)
    }

    func restore() {
        let defaults = UserDefaults.standard
        for key in keys {
            if let value = values[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
}
