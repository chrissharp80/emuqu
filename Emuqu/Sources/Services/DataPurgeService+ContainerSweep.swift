// The purge's file sweep: every container the app writes to is emptied except the
// entries the purge itself recreates, then the in-memory indexes that pointed into it
// are reset.

import Foundation

@MainActor
extension DataPurgeService {
    /// Sweeps every container, then resets what still pointed into it: the
    /// archive's and raw backup's in-memory indexes list the deleted files
    /// until reset, and every screen showing the archive is told it changed.
    static func sweepAndForget(
        archive: SessionArchive, rawBackup: RawRRBackup, scope: PurgeScope, liveSettingsFile: URL, errors: inout [String]
    ) -> Int {
        let sweptFiles = sweepAllContainers(scope: scope, liveSettingsFile: liveSettingsFile, errors: &errors)
        archive.resetInMemoryStateAfterPurge()
        rawBackup.resetInMemoryStateAfterPurge()
        NotificationCenter.default.post(name: .flowRecoveryArchiveChanged, object: nil)
        return sweptFiles
    }

    /// Everything the enumerated steps above are allowed to leave behind.
    ///
    /// ## Why a sweep
    ///
    /// A hand-maintained list of stores to delete drifts: it can only ever be
    /// as complete as the last person to remember to update it, and a store
    /// missing from it survives the purge. Stores outside `HRVArchive/` and
    /// `RRBackup/` hold data as sensitive as the archive, for example:
    ///
    ///   * `saved_routes.json`   — route trackpoints and geocoded road names
    ///                             (PRECISE LOCATION)
    ///   * `email_contacts.json` — contact names, addresses and notes
    ///   * `user_settings.json`  — age, body weight, resting HR, max HR, LTHR,
    ///                             FTP, sleep schedule
    ///   * `Assistant/artifacts.json`, `UIStateCache.json`,
    ///     `TrainingMetricsCache.json`, `beat_consistency_priors.json`
    ///
    /// Tests that assert on `Report` fields cannot see a store absent from
    /// the `Report` either.
    ///
    /// The named steps above still run (they own
    /// UserDefaults keys, the Keychain and in-memory state, which a file sweep
    /// cannot reach, and their per-step reporting is what the user reads). This
    /// sweep then removes everything else in every container that this
    /// function does not keep. A future store is covered on the day it is
    /// written.
    ///
    /// `DataPurgeServiceTests.testSweepRemovesAnUnknownFileFromEveryContainer`
    /// writes a sentinel into each root and asserts it is gone — a test that
    /// fails for stores nobody has thought of yet.
    ///
    /// `"entitlement"` does not belong here: no code in the app writes such a
    /// file. `EntitlementAnchor` stores the record in the Keychain with a
    /// `UserDefaults` cache in front of it, never on disk, so an entry here
    /// would read as protection and provide none. The intent — a wipe is not
    /// a refund — lives where the data actually is, in `defaultsKeepList`
    /// below.
    ///
    /// The one file kept is the settings file the live `SettingsManager`
    /// reads and writes (`SettingsManager.settingsURL`), in its own root only.
    /// The singleton rewrites it from in-memory state on the next mutation, so
    /// deleting it would be a race, not a wipe: `purgeLocalStores` calls
    /// `resetToDefaults()` instead, and `readBackProfile` checks the result on
    /// disk. Any other `user_settings.json` — the Documents original an older
    /// build's migration copied into the App Group and left behind — holds
    /// the same profile and is removed like everything else.
    private static func keptEntries(in root: URL, liveSettingsFile: URL) -> Set<String> {
        let settingsRoot = liveSettingsFile.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard root.resolvingSymlinksInPath().standardizedFileURL.path == settingsRoot.path else { return [] }
        return [liveSettingsFile.lastPathComponent]
    }

    /// Roots a full wipe is responsible for, each with the entries it keeps
    /// (`keptEntries(in:liveSettingsFile:)`). The App Group container also keeps its
    /// `Library/`: iOS keeps the group suite's preferences plist (swept key by
    /// key by `sweepAllDefaults`, while `UserDefaults` still holds it in
    /// memory) and its own caches there, and the app writes nothing into it.
    static func purgeRoots(_ scope: PurgeScope, liveSettingsFile: URL) -> [(url: URL, kept: Set<String>)] {
        var roots: [(url: URL, kept: Set<String>)] = []
        if let group = scope.appGroupContainer {
            roots.append((group, keptEntries(in: group, liveSettingsFile: liveSettingsFile).union(["Library"])))
        }
        roots += scope.sandboxRoots.map { (url: $0, kept: keptEntries(in: $0, liveSettingsFile: liveSettingsFile)) }
        return roots
    }

    #if DEBUG
        /// The UI-test fresh install (`AppLaunchRecovery.resetUITestStateIfRequested`):
        /// every root and every preference suite emptied, nothing kept. It runs
        /// before any store is loaded, so there is no live settings file to
        /// spare, and a new install holds no purchase cache, migration flag or
        /// sync account to keep. The App Group's `Library/` stays, as in the
        /// purge: iOS keeps the group suite's preferences plist there, which
        /// the preference step empties key by key. Returns what could not be
        /// removed.
        static func eraseForFreshInstall() -> [String] {
            var errors: [String] = []
            let scope = PurgeScope.device
            var roots: [(url: URL, kept: Set<String>)] = scope.sandboxRoots.map { ($0, []) }
            if let group = scope.appGroupContainer { roots.append((group, ["Library"])) }
            for root in roots {
                _ = sweep(root: root.url, keeping: root.kept, errors: &errors)
            }
            removeEveryStoredPreference(scope: scope, errors: &errors)
            return errors
        }
    #endif

    /// Delete every file and directory in every root that is not kept.
    /// Returns how many entries were removed (see `Report.residualFilesRemoved`).
    private static func sweepAllContainers(scope: PurgeScope, liveSettingsFile: URL, errors: inout [String]) -> Int {
        var removed = 0
        for root in purgeRoots(scope, liveSettingsFile: liveSettingsFile) {
            removed += sweep(root: root.url, keeping: root.kept, errors: &errors)
        }
        return removed
    }

    /// A root that does not exist holds nothing and is skipped. One that
    /// exists but cannot be listed is reported: its files are still there.
    private static func sweep(root: URL, keeping kept: Set<String>, errors: inout [String]) -> Int {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return 0 }
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [])
        } catch {
            errors.append(String(localized: "Could not list \(root.lastPathComponent): \(error.localizedDescription)", bundle: LanguageManager.appBundle))
            return 0
        }
        var removed = 0
        for entry in entries where !kept.contains(entry.lastPathComponent) {
            do {
                try fileManager.removeItem(at: entry)
                removed += 1
            } catch {
                errors.append(String(localized: "Could not remove \(entry.lastPathComponent): \(error.localizedDescription)", bundle: LanguageManager.appBundle))
            }
        }
        return removed
    }
}
