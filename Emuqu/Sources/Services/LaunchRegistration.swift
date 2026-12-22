import Foundation

/// What `EmuquAppDelegate` registers before the first scene, over the
/// services of the container it is handed, each step logged with its time.
///
/// Order matters for the Watch: its handlers are wired before the session
/// activates, so a queued Watch request delivered on activation finds them
/// (one with no handler is consumed by `acceptsQueuedIntent` and lost). The
/// strap restoration needs the collector, which `EmuquApp` builds before
/// UIKit calls the delegate.
@MainActor
struct LaunchRegistration {
    private let dependencies: AppDependencies

    init(_ dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    func registerBeforeFirstScene(launchedInBackground: Bool) {
        run("watch") { registerWatch() }
        run("storekit") { dependencies.services.storeKitManager.startTransactionListener() }
        run("health") { healthAccessFlow.startObserversAtLaunch() }
        run("strap restore") { restoreStrap(launchedInBackground: launchedInBackground) }
    }

    /// Handlers first, then activation (see the type's doc).
    private func registerWatch() {
        WatchWorkoutControl(dependencies).install()
        dependencies.services.watchConnectivityBridge.boot()
    }

    private var healthAccessFlow: HealthAccessLaunchFlow {
        let services = dependencies.services
        return .app(
            healthKit: dependencies.collection.healthKitManager,
            settingsManager: dependencies.app.settingsManager,
            morningNotifications: { services.morningNotificationScheduler }
        )
    }

    /// Without a collector there is no night to continue.
    private func restoreStrap(launchedInBackground: Bool) {
        guard let collector = dependencies.app.collectorBox.collector else {
            debugLog("[StrapRestore] no collector at launch; nothing restored", level: .warning)
            return
        }
        let storeKit = dependencies.services.storeKitManager
        StrapRestoration.app(collector: collector, hasAccess: { storeKit.grantsAccess })
            .restoreIfNeeded(launchedInBackground: launchedInBackground)
    }

    /// Runs one registration, logging it so a background launch shows which
    /// ran and how long each took.
    private func run(_ name: String, _ step: @MainActor () -> Void) {
        let started = Date()
        step()
        let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
        debugLog("[App][bg-launch] \(name) registered in \(elapsedMs)ms", level: .info)
    }
}
