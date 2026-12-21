import UIKit

/// The UIKit launch callback, for the work the system can wake the app for
/// before any scene exists.
///
/// HealthKit delivers new sleep samples, the Watch its requests, StoreKit
/// its unfinished transactions and Core Bluetooth the strap's link as soon as
/// the process starts, and a launch the system makes in the background may
/// never show the root view whose `.task` runs the rest of the launch. Apple:
/// in an app with scenes, `application(_:didFinishLaunchingWithOptions:)` is
/// called "as soon as the process is done launching. The system then creates
/// the scene(s)". So `LaunchRegistration` registers that work here. Each step
/// is idempotent; the root view's launch work finds them running.
///
/// The registrations run over the live container (`AppDependencies.live`):
/// they register the app's own instances, which are never a test's.
///
/// Nothing here asks for a permission: an observer query and a WCSession
/// activation prompt nothing, and the strap restoration builds a Bluetooth
/// central only for a user who has already allowed Bluetooth.
final class EmuquAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let started = Date()
        let launchedInBackground = application.applicationState == .background
        LaunchRegistration(AppDependencies.live).registerBeforeFirstScene(launchedInBackground: launchedInBackground)
        let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
        let state = application.applicationState.rawValue
        NSLog("[App][bg-launch] registrations done in %ldms (appState=%ld)", elapsedMs, state)
        debugLog("[App][bg-launch] registrations done in \(elapsedMs)ms (appState=\(state))", level: .info)
        return true
    }
}
