// A HealthKit manager of the test's own.

@testable import Emuqu
import MachO
import XCTest

extension HealthKitManager {
    /// A manager of the test's own over the archive of the container in
    /// force when a query runs, and fresh-install settings unless it is given
    /// the settings of the test's own: the host's would carry the
    /// simulator's sleep schedule, merge gap and export choices into the
    /// test. Its training queries merge that archive's workouts.
    nonisolated static func forTests(
        settingsProvider: @escaping @Sendable () -> UserSettings = { UserSettings() },
        sampleStore: (any HealthSampleStore)? = nil
    ) -> HealthKitManager {
        HealthKitManager(
            settingsProvider: settingsProvider,
            archiveProvider: { AppDependencies.current.storage.sessionArchive },
            sampleStore: sampleStore
        )
    }
}
