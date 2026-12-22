// A sync manager of the test's own, over its own archive and files.

@testable import Emuqu
import MachO
import XCTest

extension CloudKitSyncManager {
    /// A sync manager of the test's own: over `archive`, with fresh-install
    /// settings unless given others, and its bookkeeping files in
    /// `directory`, loaded (empty) before it is returned. Nothing it records
    /// reaches the app's `CloudKitSyncManager.shared`. What it keeps in
    /// standard defaults is `HostDefaults.cloudSyncBookkeeping`.
    ///
    /// Its account is confirmed while the test stands in for one
    /// (`standInForConfirmedICloudAccount`) and the stand-in is still the
    /// recorded account. It does not read the process's confirmation, which
    /// an account change the system announces during the test withdraws.
    @MainActor
    static func isolated(archive: SessionArchive, directory: URL, settings: SettingsManager? = nil) -> CloudKitSyncManager {
        let standIn = XCTestCase.standInICloudAccount
        let manager = CloudKitSyncManager(
            settingsManager: settings ?? SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json")),
            archive: archive,
            syncStateURL: directory.appendingPathComponent("sync_state.json"),
            accountConfirmation: { CloudAccountIdentity.recordedAccount == standIn }
        )
        manager.boot()
        return manager
    }
}
