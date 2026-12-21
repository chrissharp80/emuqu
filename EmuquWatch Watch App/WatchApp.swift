import HealthKit
import os
import SwiftUI
import WatchKit

// Watch target entry point.
@main
struct WatchApp: App {
    // Both objects come from the Watch target's composition root,
    // `WatchDependencies`. Background helpers (`WatchStrapConnector` pushing
    // direct-BLE HR samples) write into the SAME session manager the view
    // tree observes. Both are `@Observable`; `@State` keeps the one instance
    // for the app's life.
    @State private var sessionManager = WatchDependencies.current.sessionManager
    /// Owns the workout manager (see `WatchAppDelegate`).
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate
    /// The direct-BLE strap connector, handed to the view tree through the
    /// environment.
    @State private var strapConnector = WatchDependencies.current.strapConnector
    @Environment(\.scenePhase) private var scenePhase

    private var workoutManager: WatchWorkoutManager { appDelegate.workoutManager }

    init() {
        // The connector publishes direct-strap heart rate into the session
        // manager; wire that here, before any view exists, so a sample can
        // never arrive with nowhere to go.
        let dependencies = WatchDependencies.current
        dependencies.strapConnector.attach(sessionManager: dependencies.sessionManager)
    }

    var body: some Scene {
        WindowGroup {
            WatchLiveView(sessionManager: sessionManager, workoutManager: workoutManager)
                .environment(strapConnector)
                .onAppear { wireUp() }
                .onChange(of: scenePhase) { _, phase in followScenePhase(phase) }
                // The wrist reconnects a saved strap only when the iPhone does
                // not own it (legacy mode).
                .onChange(of: sessionManager.displayOnlyMode, initial: true) { _, displayOnly in
                    strapConnector.setAutoReconnect(!displayOnly)
                }
        }
    }

    /// Returning to the foreground re-pulls the current state so reopening the
    /// Watch app mid-workout restores the live session rather than offering a
    /// new one (a pull already in flight from launch answers it).
    /// Going to the background ends any strap discovery scan: continuous
    /// background BLE on the wrist is a battery sink.
    private func followScenePhase(_ phase: ScenePhase) {
        if phase == .background { strapConnector.appDidEnterBackground() }
        guard phase == .active else { return }
        sessionManager.requestCurrentStateFromPhone()
    }

    /// Wires the workout manager late, but deliberately does NOT re-activate
    /// WCSession: it was activated in `WatchSessionManager.init()`, and
    /// activating again opens a window where messages drop (the
    /// delegate is set after activation), so the first tap does nothing.
    ///
    /// HealthKit authorization is asked for here, on the first launch, because
    /// a workout the iPhone starts arrives while the Watch app may not be on
    /// screen to show the prompt, and a workout session cannot begin without
    /// it. The Watch app exists to run those workouts.
    ///
    /// The state pull restores a mid-workout session on relaunch, for the case
    /// where WCSession activated before this view appeared.
    ///
    /// The workout manager follows the iPhone's messages so it can end its
    /// session when the iPhone app goes silent mid-workout
    /// (`WatchAppDelegate.wire`, which a background recovery relaunch runs
    /// before any view appears).
    private func wireUp() {
        appDelegate.wire(to: sessionManager)
        Task { await workoutManager.requestAuthorizationIfNeeded() }
        sessionManager.requestCurrentStateFromPhone()
    }
}

/// The app delegate, for the two things only a delegate is told: watchOS
/// relaunched the app to hand back a workout session that was running when
/// the app was ended (a crash, memory pressure), and the iPhone started a
/// workout and opened this app for it (`HKHealthStore.startWatchApp`).
///
/// It owns the workout manager rather than `WatchApp` because either can
/// happen in the background, before any view exists, and the session has to
/// reach the same manager the views and the session manager use afterwards.
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    let workoutManager = WatchWorkoutManager()

    /// The recovery is begun before the managers are wired, so a recording
    /// state the session manager already holds starts nothing beside the
    /// session being handed back (a start waits for the recovery). Then the
    /// workout manager is wired at once rather than when the root view
    /// appears, which a background relaunch may never do: unwired, it hears
    /// nothing from the iPhone, so the phone-silence check would end a recovered
    /// workout the iPhone is still recording, and a not-recording report would
    /// never let go of one it is not.
    func handleActiveWorkoutRecovery() {
        workoutManager.recoverActiveSession()
        wire(to: WatchDependencies.current.sessionManager)
    }

    /// The iPhone started a workout and opened this app for it
    /// (`WatchWorkoutLaunch` on the iPhone), maybe in the background. The
    /// managers are wired first, as for a recovery relaunch, so the session
    /// this starts follows the iPhone's messages; a session already running
    /// or pending (the iPhone's live state got here first, a recovery) is kept.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Logger(subsystem: "com.chrissharp.flowrecovery", category: "WatchApp")
            .info("[WatchApp] handle(workoutConfiguration:) activity=\(workoutConfiguration.activityType.rawValue)")
        wire(to: WatchDependencies.current.sessionManager)
        workoutManager.start(configuration: workoutConfiguration, launchedByPhone: true)
    }

    /// Attaches the workout manager to `sessionManager` (which starts it when
    /// the iPhone is already recording) and has it follow the iPhone's
    /// messages. Both steps keep only their first call, so the recovery
    /// relaunch and the root view's appearance can each run it.
    func wire(to sessionManager: WatchSessionManager) {
        sessionManager.attach(workoutManager: workoutManager)
        workoutManager.followPhoneMessages(of: sessionManager)
    }
}
