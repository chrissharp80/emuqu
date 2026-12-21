import Foundation
import os
import SwiftUI

/// The app's long-lived services, in one place, grouped by layer.
///
/// Reaching services as `Type.shared` from wherever they are needed makes
/// the middle of the app impossible to test with a substitute and impossible
/// to read for who depends on what. So:
///
/// - This file, `AppDependencies+Overrides.swift` and the service groups
///   (`UtilityServices`, `AnalysisServices`, `AssistantServices`,
///   `CollectionServices`, `LocationServices`, `ProviderServices`,
///   `AppServices`, `StorageServices`, one file each) are the composition
///   root: `Type.shared` is read in the groups and in
///   `SharedInstances.swift`, which builds the services whose
///   construction names other services, and nowhere else
///   (`scripts/check_no_shared_outside_root.sh` enforces it).
/// - Every accessor resolves lazily, so nothing is constructed until it is
///   asked for and no service's initialiser can recurse into the container.
/// - Views read `@Environment(\.dependencies)`, which defaults to
///   `AppDependencies.current` as it is at the time of the read.
/// - Static helpers read `AppDependencies.current`.
/// - The launch work and the data purge read no container at all: they are
///   handed exactly the services they use (`launchServices`, `purgeStores`).
/// - `current` is read-only. A test makes a fresh container, sets the
///   substitute on its `overrides`, and puts it in force with `install(_:)`,
///   whose scope puts the previous container back when the test ends.
///
/// Accessors for main-actor classes are main-actor isolated, exactly as their
/// `shared` statics are; nonisolated code could not reach those before and
/// cannot now.
struct AppDependencies: Sendable {
    /// Substitutes, if any. One box for the whole container so the groups
    /// stay plain `Sendable` values.
    let overrides: Overrides

    var app: UtilityServices { UtilityServices(overrides: overrides) }
    var analysis: AnalysisServices { AnalysisServices(overrides: overrides) }
    var assistant: AssistantServices { AssistantServices(overrides: overrides) }
    var collection: CollectionServices { CollectionServices(overrides: overrides) }
    var location: LocationServices { LocationServices(overrides: overrides) }
    var providers: ProviderServices { ProviderServices(overrides: overrides) }
    var services: AppServices { AppServices(overrides: overrides) }
    var storage: StorageServices { StorageServices(overrides: overrides) }

    init() { overrides = Overrides() }
    /// The container owning `overrides`, for a service a group builds over it.
    init(sharing overrides: Overrides) { self.overrides = overrides }

    /// The container the app runs on, the one `current` starts with. The app's
    /// own instances are built over it, never over a test's container in force.
    static let live = AppDependencies()

    /// The container in force: the live services, unless a test has put a
    /// substitute in force with `install(_:)`. It has no setter, so nothing
    /// replaces it without a scope that puts the previous one back. Reads
    /// happen from any thread, which is why the storage is a lock.
    static var current: AppDependencies { storage.withLock { $0 } }

    /// Puts `container` in force until the returned scope's `end()`, which
    /// restores the container that was in force before it. For tests only:
    /// the app runs on the live container `current` starts with, and
    /// `scripts/check_explicit_dependencies.sh` fails on a call outside the
    /// test targets. Scopes end in the reverse order they began.
    static func install(_ container: AppDependencies) -> InstalledScope {
        storage.withLock { inForce in
            let scope = InstalledScope(previous: inForce)
            inForce = container
            return scope
        }
    }

    /// The span during which an installed container is in force.
    struct InstalledScope: Sendable {
        fileprivate let previous: AppDependencies

        /// Puts back the container that was in force when the scope began.
        func end() { AppDependencies.storage.withLock { $0 = previous } }
    }

    private static let storage = OSAllocatedUnfairLock<AppDependencies>(initialState: live)
}

// MARK: - Explicit dependency sets

/// The sets of services handed to the code that takes exactly what it uses
/// instead of reading `current`. Each resolver reads this container's
/// accessor when it is called, so a substitute on `overrides` reaches the
/// consumer and nothing is built before the consumer asks for it.
extension AppDependencies {
    /// What `EmuquApp`'s launch work (`AppLaunchTasks.swift`) uses.
    var launchServices: LaunchServices {
        let (app, analysis, location, services, storage) = (self.app, self.analysis, self.location, self.services, self.storage)
        return LaunchServices(
            recorderBox: { app.recorderBox },
            launchCoordinator: { app.launchCoordinator },
            powerStatePolicy: { services.powerStatePolicy },
            trainingMetricsCache: { analysis.trainingMetricsCache },
            morningNotificationScheduler: { services.morningNotificationScheduler },
            roadGeocodingService: { location.roadGeocodingService },
            savedRouteStore: { location.savedRouteStore },
            crashLogManager: { app.crashLogManager },
            workoutTrackBackup: { storage.workoutTrackBackup }
        )
    }
}
