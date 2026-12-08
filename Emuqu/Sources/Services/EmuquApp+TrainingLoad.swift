import Foundation

// App-level listeners that keep the training load current.

extension EmuquApp {
    /// Recomputes the training load when a load setting changes in Settings
    /// or arrives from iCloud.
    @MainActor
    func recomputeLoadOnSettingsChange() async {
        for await _ in NotificationCenter.default.notifications(named: .flowRecoverySettingsChanged) {
            launchServices.trainingMetricsCache().recomputeIfLoadSettingsChanged()
        }
    }

    /// Estimates FTP again when a workout is added or deleted, so a deleted
    /// best effort stops scaling every power-based load, then recomputes the
    /// load if the estimate moved. Only changes after launch: the launch scan
    /// covers the rest.
    @MainActor
    func updateFTPEstimateOnWorkoutChange() async {
        let archive = collector.archive
        var changes = ArchivedWorkoutChanges(reflected: ArchivedWorkoutChanges.fingerprint(of: archive.store.entries))
        for await _ in NotificationCenter.default.notifications(named: .flowRecoveryArchiveChanged) {
            guard changes.noteChange(to: ArchivedWorkoutChanges.fingerprint(of: archive.store.entries)) else { continue }
            await FTPAutoEstimator.recomputeIfNeededAndWait(archive: archive)
            launchServices.trainingMetricsCache().recomputeIfLoadSettingsChanged()
        }
    }
}
