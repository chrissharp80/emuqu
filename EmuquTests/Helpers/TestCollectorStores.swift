// The stores a test's collector and workout recorder write, in a folder of the test's own.

@testable import Emuqu
import Foundation

/// The stores a test's collector and workout recorder write, each under a
/// folder the test owns and removes in `tearDown`.
///
/// Unit tests run inside the app host, so a collector built with its default
/// raw backup (`RawRRBackup.app()`) or baseline (`BaselineTracker()`), or a
/// recorder over `WorkoutServices(.current)` (`WorkoutTrackBackup.shared`),
/// writes and resets the host's own files, and its results depend on what
/// the host left there.
enum TestCollectorStores {
    /// Raw beat backups in `directory`'s `RRBackup` folder.
    static func rawBackup(in directory: URL) -> RawRRBackup {
        RawRRBackup(directory: directory.appendingPathComponent(AppConfig.backupDirectoryName, isDirectory: true))
    }

    /// A baseline kept in `directory`'s `HRVBaseline.json`.
    static func baselineTracker(in directory: URL) -> BaselineTracker {
        BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))
    }

    /// Workout track backups in `directory`'s `WorkoutBackup` folder.
    static func workoutTrackBackup(in directory: URL) -> WorkoutTrackBackup {
        WorkoutTrackBackup(directory: directory.appendingPathComponent("WorkoutBackup", isDirectory: true))
    }

    /// The services of `dependencies` (a fresh container unless given), with
    /// its workout track backups in `directory`'s `WorkoutBackup` folder.
    static func workoutServices(in directory: URL, over dependencies: AppDependencies = AppDependencies()) -> WorkoutServices {
        dependencies.overrides.workoutTrackBackup = workoutTrackBackup(in: directory)
        return WorkoutServices(dependencies)
    }
}
