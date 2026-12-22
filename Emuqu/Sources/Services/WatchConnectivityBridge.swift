import Combine
import Foundation
import os
import WatchConnectivity

extension Notification.Name {
    /// Posted when the user taps Save & Done on the Watch summary, with the
    /// tap's time under `WatchConnectivityBridge.stopTappedAtKey` when the
    /// Watch stamped one. `WatchWorkoutControl` posts it once the recorder
    /// has cleared its summary; `FitnessTabView` hears it and closes the
    /// post-workout sheet.
    static let watchAcknowledgedFinished = Notification.Name("FlowRecoveryWatchAcknowledgedFinished")
}

// MARK: - Watch Connectivity Bridge (iOS side)
//
// Runs on the iOS app. Sends live workout state (HR, pace, distance, α1, band)
// to the paired Watch app so it can render a glanceable live screen during a
// workout. Receives HR fallback samples from the Watch when the Polar strap
// drops mid-session or during the HRR capture window.
//
// Protocol is message-based (no background file transfer) — small JSON
// payloads over the active WC session. The Watch app is a thin observer, so
// traffic is one-way dominant (iOS → Watch) with occasional replies.
//
// Message keys are stringly typed on purpose: they stay stable across Watch
// target recompiles without requiring codegen.
//
// The class holds the message vocabulary, callbacks, state, setup and the
// display-mode mirror; the WCSession delegate is in `+Session`, what the Watch
// is shown in `+LiveStatePush`, getting it there in `+Transport`, and the
// start/stop/save-state commands in `+WorkoutCommands`.
@Observable
@MainActor
final class WatchConnectivityBridge: NSObject {
    enum MessageKey: String {
        case type
        case displayOnlyMode  // Bool. iOS pushes the user's
                              // `watchDisplayOnlyMode` setting so the Watch
                              // can hide pairing UI / strap pills when the
                              // phone owns the strap. Default true on both
                              // sides so a missing payload is treated as
                              // display-only.
        case heartRate
        case peakHR
        case userMaxHR
        case hrPercentOfMax
        case elapsedSec
        case distanceMeters
        /// Pace rendered on the iOS side using the user's unit preference.
        /// Example values: "5:12 /mi", "3:14 /km". Watch displays the
        /// string as-is so unit drift can't happen.
        case paceDisplay
        /// Pace as a number, so the Watch writes it in its own language with
        /// the unit `units` names. `paceDisplay` stays for Watch builds that
        /// predate it.
        case paceSecPerKm
        case alpha1
        /// The α1 band in the iPhone's app language, for Watch builds that
        /// predate `bandCode`.
        case band
        /// The α1 band as a `LiveDFAAnalyzer.Band` raw value, which the Watch
        /// names in its own language.
        case bandCode
        /// Why α1 is or is not shown: a `LiveDFAAnalyzer.Status.code`
        /// ("ok", "warmup", "stalled", "fitFailed", "tooManyArtifacts"). The
        /// Watch shows `alpha1` only with "ok", so a value never reads as
        /// current when the phone has stopped computing it.
        case alpha1Status
        case sport
        case cadenceSpm
        case elevationGainMeters
        case targetZone
        case units
        case isRecording
        case isPaused
        case autoPaused
        case event
        // Strap-state push
        case strapConnected
        case strapDeviceName
        case strapBatteryPct
        /// Reply-handler payloads use these. `error` is the phone's wording
        /// of a refusal, for Watch builds that predate `errorCode`;
        /// `errorCode` is a `WatchControlRefusal` raw value, which the Watch
        /// words in its own language.
        case ok
        case error
        case errorCode
    }

    enum MessageType: String {
        case liveState             // iOS → Watch live metrics snapshot
        case strapState            // iOS → Watch Polar strap status (connected / battery / name) — pushed independently of workout pipeline so the Watch's pre-workout UI can show "strap ready"
        case startWorkout          // iOS → Watch "begin HKWorkoutSession for HR fallback"
        case stopWorkout           // iOS → Watch "end session"
        case watchHRSample         // Watch → iOS incoming HR sample (fallback)
        case watchStrapSample      // Watch → iOS direct-BLE strap sample (HR + RR intervals). Sent by `WatchStrapConnector` whenever the Watch is paired directly to a chest strap.
        case startVoiceChat        // Watch → iOS "user tapped Talk on my wrist; start AI chat on the phone"
        case startWorkoutFromWatch // Watch → iOS "user tapped Start on my wrist; launch the workout here"
        case stopWorkoutFromWatch  // Watch → iOS "user tapped Stop on my wrist; end the current workout"
        case pauseWorkoutFromWatch  // Watch → iOS "user tapped Pause on my wrist"
        case resumeWorkoutFromWatch // Watch → iOS "user tapped Resume on my wrist"
        case acknowledgeFinishedFromWatch // Watch → iOS "user tapped Save & Done on the Watch summary"
        case requestStrapState     // Watch → iOS "send me the current strap status now" (Watch fires on activation so it never has to wait for the next iOS-pushed change)
        case requestCurrentState   // Watch → iOS "send me the current live workout snapshot now" (Watch fires on activation / foreground so a relaunch mid-workout restores the live session instead of offering a new one). Reply IS the liveState payload.
        case coachAlert            // iOS → Watch "play a wrist haptic for a coach alert" (`urgent`, `firedAt`); a late one is dropped on the Watch
        case workoutSaveState      // iOS → Watch "the workout that just ended was not saved" (`notSaved`): an accidental start the summary offers to save
        // There is no voice-trigger (iOS → Watch) or stop-voice-chat
        // (Watch → iOS) message: the Watch has no UI for either. Add them
        // with both a sender and a handler if it grows one.
    }

    // MARK: - Cross-process hooks

    /// Called on the main actor when the Watch requests a voice-chat action.
    /// Set by the app wiring layer to point at the shared
    /// `VoiceConversationController`; left as a closure so this bridge stays
    /// decoupled from the voice stack (bridge is networking, voice is audio).
    ///
    /// Returns nil when the request was accepted, or why it was refused, for
    /// the Watch to surface: the wiring in `EmuquApp` refuses a user the
    /// paywall would stop on the phone, as it does a Watch Start.
    var onStartVoiceChatFromWatch: (() -> WatchControlRefusal?)?

    /// Called when the Watch sends `requestStrapState` (typically right
    /// after WCSession activation on the Watch side). Set by
    /// `mirrorStrapState(from:)` so the Watch gets the latest strap state
    /// immediately on activation, even when no Polar event has fired since
    /// iOS launched.
    var onRequestStrapStateFromWatch: (() -> Void)?

    /// Called when the iOS-side WCSession finishes activating with the
    /// Watch reachable. Set by `mirrorStrapState(from:)` so the very
    /// first thing iOS does after the connection is live is push the
    /// current strap snapshot — without this, the change observation
    /// might never fire (strap is stable, no events) and the Watch
    /// would sit in "no strap" forever even when iOS knows otherwise.
    var onWCSessionActivated: (() -> Void)?

    /// Called on the main actor when the Watch asks us to start a workout.
    /// `sportRaw` is the `Sport.rawValue` string ("run", "walk", "bike",
    /// "treadmill", etc.; `Sport` raw values) selected by the user on the Watch. `targetZone`
    /// is optional — if the Watch picker set one, carry it through so
    /// zones configured on the wrist are honoured on the phone.
    /// Wired at app-launch so a wrist tap can begin a phone-tracked
    /// workout even when the iOS app is suspended (iOS wakes the app
    /// to deliver the WC message — as long as the user hasn't
    /// force-quit it).
    ///
    /// Returns nil when the request was accepted, or why it was refused, for
    /// the Watch to surface (`WatchWorkoutControl` refuses a sport it cannot
    /// parse, and a user the paywall would stop on the phone). The
    /// start itself runs asynchronously, so a recorder failure is logged on
    /// the phone, not sent back.
    var onStartWorkoutFromWatch: ((_ sportRaw: String, _ targetZone: Int?) -> WatchControlRefusal?)?

    /// The `watchAcknowledgedFinished` userInfo key for the `Date` Done was
    /// tapped on the wrist.
    nonisolated static let stopTappedAtKey = "tappedAt"

    /// Called on the main actor when the Watch asks us to stop the active
    /// workout, with when the End was tapped on the wrist (the message's
    /// `ts`; nil when it carries none). A queued End reaches the phone long
    /// after the tap, and the workout ends at the tap. Same reply-contract as
    /// start; a stop is never refused, so it always returns nil.
    var onStopWorkoutFromWatch: ((_ tappedAt: Date?) -> WatchControlRefusal?)?

    /// Called on the main actor when the Watch asks us to pause the
    /// active workout, with when the Pause was tapped (the message's `ts`;
    /// nil when it carries none): a live send that failed is queued and
    /// arrives after the tap, and the workout pauses at the tap.
    /// Reply-contract matches start/stop.
    var onPauseWorkoutFromWatch: ((_ tappedAt: Date?) -> WatchControlRefusal?)?

    /// Called on the main actor when the Watch asks us to resume the
    /// active workout, with when the Resume was tapped (the message's `ts`;
    /// nil when it carries none): a queued Resume arrives after the tap, and
    /// the workout resumes at the tap. Reply-contract matches the others.
    var onResumeWorkoutFromWatch: ((_ tappedAt: Date?) -> WatchControlRefusal?)?

    /// Called on the main actor when the user taps Save & Done on the
    /// Watch summary. The workout has already been archived at stop
    /// time; this is just the "dismiss the post-workout sheet on the
    /// phone so it's not sitting there next time you pick it up" hook.
    /// Reply-contract matches the other control messages. Handed the time
    /// Done was tapped, like a stop, pause or resume.
    var onAcknowledgeFinishedFromWatch: ((_ tappedAt: Date?) -> WatchControlRefusal?)?

    // MARK: Published

    /// True when a Watch is paired to this iPhone. Independent of
    /// `WCSession.isReachable` (which is true only while the Watch app is in
    /// the foreground). `isWatchPaired` reads `WCSession.isPaired`,
    /// which iOS sets the moment a Watch is paired in the iOS Watch
    /// app — it stays true even when the Watch is asleep or
    /// disconnected. Use this as the "should I fall back to Watch
    /// wrist HR when no strap is paired?" signal.
    nonisolated var isWatchPaired: Bool {
        guard WCSession.isSupported() else { return false }
        return WCSession.default.isPaired
    }
    /// Latest HR sample received from the Watch (fallback when strap is gone).
    /// Setting it stamps `latestWatchHRAt`; clearing it clears the stamp.
    var latestWatchHR: Int? {
        didSet { latestWatchHRAt = latestWatchHR == nil ? nil : Date() }
    }
    /// When the Watch last sent `latestWatchHR`. Nil before the first sample
    /// and after the Watch becomes unreachable, so a Watch that stopped
    /// sending reads as stale rather than leaving its last reading behind.
    private(set) var latestWatchHRAt: Date?

    /// Latest direct-BLE strap sample relayed from the Watch — HR plus
    /// the RR intervals from that notification. Source: `watchStrapSample`
    /// messages sent by the Watch's `WatchStrapConnector` whenever the
    /// user paired a chest strap directly to the wrist. Consumers (the
    /// workout recorder pipeline) can fold these in as a fallback when
    /// iOS's own PolarManager isn't holding a strap connection.
    var latestWatchStrapHR: Int?
    var latestWatchStrapAt: Date?
    /// Accumulating queue of un-consumed RR samples, each beat with the time
    /// it ended by the Watch's clock (`WatchStrapBeat`). The
    /// recorder ticks at 1 Hz; the Watch may forward 2-3 samples per
    /// tick during dense beat periods. Reading only `latestWatchStrap…`
    /// drops samples in that window. The recorder calls
    /// `drainPendingWatchStrapRR()` on each tick to claim everything
    /// queued since the last drain.
    var pendingWatchStrapRR: [WatchStrapBeat] = []
    let pendingWatchStrapRRLock = NSLock()

    /// Pop all queued Watch-routed RR intervals. Returned in arrival
    /// order. Called by the workout ticker's
    /// `consumeWatchRoutedStrapFallback` whenever a Watch strap sample is
    /// under 10 s old (the beats are used only while the phone's own strap
    /// is silent, but drained either way), and at workout start
    /// (`StartBaselines`), which discards what queued before the workout.
    func drainPendingWatchStrapRR() -> [WatchStrapBeat] {
        pendingWatchStrapRRLock.lock()
        defer { pendingWatchStrapRRLock.unlock() }
        let drained = pendingWatchStrapRR
        pendingWatchStrapRR.removeAll(keepingCapacity: true)
        return drained
    }

    /// Highest `ts` field we've already processed from a queued Watch intent
    /// (applicationContext or transferUserInfo). `acceptsQueuedIntent` drops
    /// one not newer than it, so a context delivered again — the framework
    /// re-delivers the latest on activation — does not run (e.g.) two
    /// startWorkoutFromWatch calls in a row. The live `didReceiveMessage`
    /// path does not record it: the Watch sends each intent on one channel.
    @MainActor var lastProcessedContextTimestamp: Double = 0

    /// When the workout now recording began, worked out from its first live
    /// tick (that tick's time minus its elapsed seconds); nil when no workout
    /// is recording. A queued Watch stop, pause or resume stamped before it
    /// was meant for an earlier workout and is dropped.
    @ObservationIgnored @MainActor var liveWorkoutStartedAt: Date?

    // MARK: Config

    /// The settings whose `watchDisplayOnlyMode` is mirrored to the Watch.
    private let settingsManager: SettingsManager
    /// The chat, whose disclaimer a Watch Talk request checks.
    let assistantViewModel: @MainActor () -> AssistantViewModel
    /// The voice controller a Watch Talk request reports the state of.
    let voiceConversation: @MainActor () -> VoiceConversationController

    /// WCSession is process-wide and thread-safe. Marked `nonisolated` so
    /// the transport queue can read it without an actor hop.
    nonisolated var session: WCSession? {
        guard WCSession.isSupported() else { return nil }
        return WCSession.default
    }

    /// Dedicated serial queue for all WCSession transport work. Keeping the
    /// bridge @MainActor is right for publishing — SwiftUI needs
    /// `latestWatchHR` on main — but `WCSession.sendMessage`
    /// itself is thread-safe and can block briefly on XPC under load (queue
    /// backup when the Watch is unreachable but `isReachable` hasn't flipped
    /// yet, bad transport state, etc.). Running sends on this queue removes
    /// the main-thread freeze risk regardless of what the system is doing.
    nonisolated let wcQueue = DispatchQueue(
        label: "com.chrissharp.flowrecovery.watchbridge.transport",
        qos: .utility
    )

    /// Skip WCSession activation when the user
    /// has Watch connectivity disabled. Reads via the UserDefaults mirror
    /// because this class is built by the app's stored-property initialisers and may run
    /// before SettingsManager has read its JSON file from the App Group
    /// container.
    ///
    /// The delegate is wired synchronously so any incoming Watch message
    /// lands on this instance. Activation is `boot()`'s.
    ///
    /// The chat and the voice controller are resolvers, read when a Watch
    /// Talk request is answered, so building the bridge builds neither.
    init(
        settingsManager: SettingsManager,
        assistantViewModel: @escaping @MainActor () -> AssistantViewModel,
        voiceConversation: @escaping @MainActor () -> VoiceConversationController
    ) {
        NSLog("[WatchBridge] init() — entry (lightweight; activate() deferred to boot())")
        self.settingsManager = settingsManager
        self.assistantViewModel = assistantViewModel
        self.voiceConversation = voiceConversation
        super.init()
        guard let session else {
            NSLog("[WatchBridge] init() — WCSession not supported, returning")
            return
        }
        guard UserSettings.performanceFlag(.enableWatchConnectivity) else {
            NSLog("[WatchBridge] init() — Watch connectivity disabled in Settings, skipping activate()")
            return
        }
        session.delegate = self
    }

    /// Activates the WCSession. Called from
    /// `application(_:didFinishLaunchingWithOptions:)` (`LaunchRegistration`),
    /// before any scene and after `WatchWorkoutControl` has wired every
    /// handler, so a Watch request that wakes the app in the background, or
    /// one queued on the Watch and delivered on activation, finds its
    /// handler. Apple: the session "must be configured and activated before
    /// you attempt to send messages or obtain information about the state of
    /// the connection", and `activate()` "executes asynchronously", so it does
    /// not hold the launch; the log line `[App][bg-launch] watch registered
    /// in N ms` measures what it costs there.
    ///
    /// **Idempotent.** The root view's launch work calls it again; the
    /// `didActivate` flag short-circuits repeated calls so the session is
    /// activated once per process.
    ///
    /// The delegate is set here too: `init` sets it only when Watch
    /// connectivity was on at init, and a flag turned on between the two
    /// would otherwise activate a session no callback reaches.
    func boot() {
        guard !didActivate.withLock({ $0 }) else { return }
        guard let session else { return }
        guard UserSettings.performanceFlag(.enableWatchConnectivity) else { return }
        didActivate.withLock { $0 = true }
        session.delegate = self
        // Prime the watchDisplayOnlyMode mirror so the first WCSession
        // callback doesn't see the safe-default `true` placeholder.
        // Then subscribe to settings changes to keep the mirror fresh.
        let settingsManager = settingsManager
        Self.refreshCachedWatchDisplayOnlyMode(from: settingsManager)
        Task { @MainActor in Self.armWatchDisplayModeObservation(settingsManager) }
        NSLog("[WatchBridge] boot() — calling session.activate()")
        session.activate()
        NSLog("[WatchBridge] boot() — session.activate() returned")
    }

    /// Combine subscriptions for the watchDisplayOnlyMode
    /// mirror. See `cachedWatchDisplayOnlyMode` doc-comment for why
    /// this exists.
    /// Re-arms itself: `withObservationTracking` is one-shot. `SettingsManager`
    /// is not main-actor-isolated, so this reads the settings directly instead of
    /// going through `ObservationLoop` (whose owner must be Sendable).
    @MainActor
    private static func armWatchDisplayModeObservation(_ settingsManager: SettingsManager) {
        withObservationTracking {
            _ = settingsManager.settings.watchDisplayOnlyMode
        } onChange: {
            Task { @MainActor in
                Self.refreshCachedWatchDisplayOnlyMode(from: settingsManager)
                Self.armWatchDisplayModeObservation(settingsManager)
            }
        }
    }

    /// Tracks whether boot() has run. Behind a lock so it can be read from
    /// any thread without a hop to the main actor.
    @ObservationIgnored private let didActivate = OSAllocatedUnfairLock(initialState: false)

    // MARK: - Strap and display-mode mirrors

    /// Whether `mirrorStrapState` has run in this process.
    @ObservationIgnored var strapMirrorInstalled = false

    /// Lock-protected mirror of the injected settings' `watchDisplayOnlyMode`.
    /// Avoids a `DispatchQueue.main.sync` hop, which iOS
    /// 26 flags as "Potential Structural Swift Concurrency
    /// Issue: unsafeForcedSync called from Swift Concurrent context"
    /// — `WCSession` delegate callbacks land on a background queue,
    /// and synchronously waiting for the main thread there means
    /// that if main is busy (animating, archive walking, sheet
    /// presenting) the WCSession queue blocks for that duration, and
    /// from a Swift Concurrency cooperative-pool task `main.sync`
    /// risks deadlock entirely. The mirror is read with a quick lock
    /// (microseconds, no actor hop) and refreshed on every
    /// `SettingsManager` change via the `withObservationTracking` loop
    /// that `boot()` starts.
    nonisolated private static let cachedWatchDisplayOnlyMode = OSAllocatedUnfairLock(initialState: true)

    /// Lock-protected snapshot read. Safe from any thread. Returns the
    /// last mirrored value (or the safe default `true` until the first
    /// settings refresh fires post-launch).
    nonisolated static func watchDisplayOnlyMode() -> Bool {
        cachedWatchDisplayOnlyMode.withLock { $0 }
    }

    /// Refresh the mirror. Called from MainActor whenever the relevant
    /// SettingsManager field changes. Safe to call from anywhere
    /// MainActor-isolated.
    @MainActor
    static func refreshCachedWatchDisplayOnlyMode(from settingsManager: SettingsManager) {
        let value = settingsManager.settings.watchDisplayOnlyMode
        cachedWatchDisplayOnlyMode.withLock { $0 = value }
    }
}
