import Foundation
import os
import WatchConnectivity
import WatchKit

// Watch-side counterpart to iOS `WatchConnectivityBridge`. Receives the live
// state snapshot, unpacks it for the UI, and forwards workout-control
// messages to the HKWorkoutSession manager.
//
// The Watch target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so
// this class and its observed state are main-actor isolated. The WCSession
// delegate callbacks are `nonisolated`: they decode on WatchConnectivity's
// queue and hop to the main actor with only the decoded values.
@Observable
final class WatchSessionManager: NSObject {
    /// Process-wide instance, read only by the Watch target's composition
    /// root (`WatchDependencies`). `WatchApp` holds it as a `@State`
    /// and hands it to background helpers (`WatchStrapConnector` for
    /// direct-BLE samples), so they push data into the same view-model the
    /// view tree observes.
    static let shared = WatchSessionManager()
    // MARK: Live metrics (pushed from phone)

    var heartRate: Int?
    var peakHR: Int = 0
    var hrPercentOfMax: Int?
    var elapsedSeconds: Int = 0
    var distanceMeters: Double = 0
    /// iPhone-rendered pace string using the user's unit preference so
    /// we can't drift (e.g. show /km when the user prefers /mi). Nil
    /// while the latest live tick carries no pace.
    var paceDisplay: String?
    var alpha1: Double?
    var band: String = "—"
    var sportLabel: String = String(localized: "Workout")
    var cadenceSpm: Double?
    var elevationGainMeters: Double = 0
    var targetZone: Int?
    /// "metric" or "imperial" — used for distance/elevation formatting on
    /// the Watch. Pace is pre-formatted on iPhone.
    var unitsPreference: String = "metric"
    /// True while iOS is actively recording. Drives Stop-button visibility.
    var isRecording: Bool = false
    /// True while the iPhone workout is paused (manual or auto).
    var isPaused: Bool = false
    /// True when the current pause was auto-triggered. Lets the Watch
    /// distinguish "I paused this" from "the app paused for me."
    var autoPaused: Bool = false
    /// True immediately after `isRecording` flips true → false. Drives
    /// the Save & Done completion screen. Cleared when the user taps
    /// Save & Done or the next workout starts.
    var justCompleted: Bool = false

    /// True when the iPhone left the workout that just ended unsaved as an
    /// accidental start, so the completion screen says nothing was saved.
    /// Cleared when it is saved on the iPhone, the user taps Done, or the
    /// next workout starts.
    var workoutNotSaved: Bool = false

    /// True from the moment the user taps Start on the Watch until iOS
    /// confirms the workout actually began (`isRecording` flips true)
    /// OR the safety timeout expires. Drives a "Starting…" overlay on
    /// the Start screen and disables the Start button so the user
    /// can't tap repeatedly thinking nothing happened.
    ///
    /// Without this gate the Start button looks dead and gets tapped
    /// repeatedly: WCSession reachability can be flaky, and the message
    /// takes a few seconds to land, iOS to fire the recorder, and the next
    /// live-state push to flip `isRecording`.
    var startWorkoutRequestInFlight: Bool = false

    /// True from the moment the user taps "Talk to AI" until iOS
    /// confirms the voice controller transitioned out of `.idle`, or
    /// the safety timeout expires. Same UX rationale as
    /// `startWorkoutRequestInFlight`.
    var voiceChatRequestInFlight: Bool = false

    /// Latest voice-chat state pushed by iOS (idle / starting /
    /// listening / thinking / speaking). Lets the Watch's Talk button
    /// switch label and color while a session is live so the user
    /// can see at a glance whether iOS is paying attention.
    var voiceChatStateLabel: String = "idle"

    /// The iPhone's `Sport` raw value for the current workout, so the Watch's
    /// own workout session is the same kind of workout.
    @ObservationIgnored var sportRaw: String?

    /// Until when a control or voice-chat result owns `statusLine`. The
    /// per-message "Connected" line waits until then, or the iPhone's answer
    /// would be overwritten by the next 1 Hz tick before it could be read.
    @ObservationIgnored var statusHeldUntil: Date = .distantPast
    private static let controlStatusHold: TimeInterval = 8

    @ObservationIgnored var startWorkoutTimeoutTask: Task<Void, Never>?
    /// Send time of the newest recording state applied; see `applyRecording`.
    @ObservationIgnored var lastRecordingStateSentAt: Double = 0
    /// True while a `requestCurrentState` round trip is outstanding; see
    /// `requestCurrentStateFromPhone`.
    @ObservationIgnored var currentStateRequestInFlight = false
    @ObservationIgnored var voiceChatTimeoutTask: Task<Void, Never>?

    // MARK: Connection state

    /// True once WCSession has finished activating on this Watch.
    var isActivated = false
    /// True when iOS app is reachable (foreground-ish on phone).
    var isReachable = false
    /// Diagnostic: number of live-state messages received from iOS.
    @ObservationIgnored var messagesReceived: Int = 0
    /// Diagnostic: last error / status line, shown on the watch when
    /// something is wrong ("No phone reachable", etc.)
    var statusLine: String = String(localized: "Starting…")

    /// Watch behavior mode (display-only vs legacy
    /// strap-pair-on-wrist). True = the iPhone owns the strap and the
    /// workout session; the Watch just shows live stats and never
    /// starts an HKWorkoutSession on its own. Defaults to true so a
    /// missing payload keeps the simpler behavior. Updated from each
    /// iOS push and remembered across launches, so a launch with the phone
    /// out of range still knows whether the wrist owns the strap.
    var displayOnlyMode: Bool = UserDefaults.standard.object(forKey: WatchSessionManager.displayOnlyModeKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(displayOnlyMode, forKey: Self.displayOnlyModeKey) }
    }
    nonisolated private static let displayOnlyModeKey = "WatchSessionManager.displayOnlyMode"

    /// When display-only mode is on, the iPhone owns the strap and the Watch
    /// mirrors the iPhone's BLE state to drive the Start button's colour and
    /// hint. iOS pushes a `strapState` payload (`strapConnected`, device name)
    /// after its WCSession activates and on every change of the strap's
    /// connection, device or battery. False until the first push arrives
    /// (the Watch just woke up), so the tint reads "no strap" until iOS reports.
    var phoneStrapConnected: Bool = false
    var phoneStrapDeviceName: String?

    // In legacy mode the Watch holds the strap itself through
    // `WatchStrapConnector`, which sees disconnects in real time; its state
    // is read from the connector, not from these mirrored fields. See
    // `WatchStrapPairingView`.

    // Direct Watch-to-strap BLE.
    //
    // `directStrapHeartRate` is the most recent HR sample read directly
    // from a chest strap paired to the Watch (via `WatchStrapConnector`),
    // independent of whatever the iPhone has been doing. When this is
    // non-nil and fresh it takes precedence over `heartRate` (which is
    // the iPhone-pushed live state). The Watch UI prefers a real strap
    // beat over an iPhone-derived value when both are available.
    var directStrapHeartRate: Int?
    /// The newest direct-strap reading is still current; turned off
    /// `directStrapFreshness` after it, which re-renders the screen.
    var directStrapIsFresh = false

    /// How long a direct-strap reading stays current. After that the strap
    /// is taken to be silent and the screen falls back to the phone's relay
    /// (wrist HR or iPhone-side strap).
    static let directStrapFreshness: TimeInterval = 4

    /// Turns `directStrapIsFresh` off when the newest direct-strap reading
    /// goes stale; see `applyDirectStrapHR`.
    @ObservationIgnored var directStrapExpiryTask: Task<Void, Never>?

    let log = Logger(subsystem: "com.chrissharp.flowrecovery", category: "WatchSessionManager")
    @ObservationIgnored private(set) var workoutManager: WatchWorkoutManager?
    /// Called after every message from the iPhone app has been applied, with
    /// the iPhone's recording state in it (`WatchWorkoutManager.followPhoneMessages`).
    @ObservationIgnored var onPhoneMessageApplied: ((_ phoneRecording: Bool) -> Void)?

    /// Activate WCSession as early as possible — when the composition root
    /// first reads `shared`, well before the first view appears. Activating
    /// in `.onAppear` leaves
    /// a window where the user can tap a button (Start workout, voice chat)
    /// before the session is active; the `sendMessage` calls then fail
    /// silently and the Watch appears dead. The workout manager isn't
    /// owned by the session manager, so it is wired separately by
    /// `attach(workoutManager:)` (`WatchAppDelegate.wire`, run when the root
    /// view appears or on a workout-recovery relaunch, whichever is first).
    override init() {
        super.init()
        guard WCSession.isSupported() else {
            statusLine = Self.phoneUnreachableStatus
            return
        }
        let session = WCSession.default
        // Set the delegate BEFORE activate() so the activation reply can't
        // race past us — Apple's docs are explicit on this ordering.
        session.delegate = self
        session.activate()
        log.info("[WatchSession] init() activated WCSession")
        statusLine = String(localized: "Connecting to phone…")
    }

    /// Wire the workout manager (`WatchAppDelegate.wire`). Safe to call
    /// repeatedly (e.g. on every .onAppear); only the first call sticks.
    func attach(workoutManager: WatchWorkoutManager) {
        if self.workoutManager == nil {
            self.workoutManager = workoutManager
            // If we relaunched straight into a running workout
            // (the `requestCurrentState` reply already flipped `isRecording`
            // true before the view wired up the manager), start the
            // keep-alive HKWorkoutSession now. Without it watchOS re-suspends
            // the app the instant the wrist drops and the session is lost
            // again. `start()` is idempotent, so a later isRecording-driven
            // start is a no-op.
            if isRecording {
                workoutManager.start(sportRaw: sportRaw)
            }
        }
    }

    // MARK: - Control status

    /// Shown when a Start, Talk or control tap finds the phone out of reach,
    /// and when this Watch cannot talk to an iPhone at all.
    static var phoneUnreachableStatus: String { String(localized: "iPhone not reachable") }

    /// Shows the answer to something the user tapped, and keeps it on screen
    /// for `controlStatusHold` (see `statusHeldUntil`).
    func showControlStatus(_ status: String) {
        statusLine = status
        statusHeldUntil = Date().addingTimeInterval(Self.controlStatusHold)
    }
}
