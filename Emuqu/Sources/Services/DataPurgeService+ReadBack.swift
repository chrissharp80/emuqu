// After every step ran: each store read back so the report shows what still holds
// data instead of assuming success.

import Foundation

@MainActor
extension DataPurgeService {
    /// The steps whose store calls report no failure of their own, each read
    /// back from the store after every step ran, so the page shows "ERROR"
    /// for a store that still holds data instead of assuming success. Where
    /// the store persists, what it persisted is read, not its memory.
    struct ReadBack {
        let cloudSyncStateReset: Bool
        let conversationsCleared: Bool
        let userFactsCleared: Bool
        let disclaimerReset: Bool
        let assistantDisclaimerReset: Bool
        let unitsPreferenceReset: Bool
        let breadcrumbsCleared: Bool
    }

    /// The breadcrumb, conversation and facts checks are queued behind each
    /// store's pending clear, erase or write, so they see its result. The
    /// conversation and facts are read from their files: a file that cannot
    /// be read or decoded is not reported as cleared. Both disclaimer flags
    /// and the units preference are read from `UserDefaults`, where they are
    /// stored; the assistant's flag must also be off in the view model, which
    /// gates on its own copy.
    static func readBackClearedStores(
        settingsManager: SettingsManager, cloudSync: CloudKitSyncManager, stores: Stores
    ) -> ReadBack {
        let assistant = stores.assistant
        let facts = assistant.userFactsStore()
        let breadcrumbs = stores.location.breadcrumbStore()
        return ReadBack(
            cloudSyncStateReset: cloudSync.lastSyncDate == nil && !cloudSync.zoneCreated,
            conversationsCleared: assistant.conversationStore().isEmptyOnDisk(),
            userFactsCleared: facts.facts.isEmpty && facts.persistedFacts()?.isEmpty == true,
            disclaimerReset: !settingsManager.hasAcceptedDisclaimer,
            assistantDisclaimerReset: !UserDefaults.standard.bool(forKey: AssistantViewModel.disclaimerKey)
                && !assistant.assistantViewModel().hasAcceptedDisclaimer,
            unitsPreferenceReset: UnitsPreferenceStore.current == .auto,
            breadcrumbsCleared: !breadcrumbs.hasActiveTrail() && !breadcrumbs.hasArchiveFile()
        )
    }

    /// What `purgeLocalStores` resets the settings to: a fresh install's,
    /// with iCloud sync left off.
    private static var purgedSettings: UserSettings {
        var settings = UserSettings()
        settings.iCloudSyncEnabled = false
        return settings
    }

    /// The "Profile" line: the reset is an asynchronous write whose failure
    /// the settings manager only logs, so the pending write is flushed here
    /// and the file read back. It must hold `purgedSettings`; a write, read or
    /// decode error, or any other profile on disk, is reported.
    static func readBackProfile(settingsManager: SettingsManager, errors: inout [String]) -> Bool {
        let label = String(localized: "Profile", bundle: LanguageManager.appBundle)
        do {
            guard try settingsManager.flushedFileHolds(purgedSettings) else {
                let detail = String(localized: "the saved settings still hold an earlier profile", bundle: LanguageManager.appBundle)
                errors.append(String(localized: "\(label): \(detail)", bundle: LanguageManager.appBundle))
                return false
            }
            return true
        } catch {
            errors.append(String(localized: "\(label): \(error.localizedDescription)", bundle: LanguageManager.appBundle))
            return false
        }
    }
}
