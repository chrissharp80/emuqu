import CoreMotion
import Foundation
import UIKit

// `start()`: the start sequence and its deferred tail. The source it records
// from, the state it resets, the sensors it brings up, the context providers,
// the recording-state write and the interval plan each have their own
// `WorkoutSessionLifecycle+` file; pause and resume live in `WorkoutPauseControl`.

extension WorkoutSessionLifecycle {
    // MARK: - Public control

    /// Start a workout session with an explicit HR source.
    /// - `strap`: requires a connected, not-already-busy Polar strap.
    /// - `watch`: starts the Watch's HKWorkoutSession as the primary; no
    ///   strap needed.
    /// - `none`: no HR at all; pure motion tracking.
    /// - `intervalPlan`: optional structured plan. When provided, the recorder
    ///   drives an `IntervalController` that advances through each step by
    ///   time/distance and announces transitions via the voice coach.
    ///
    /// Everything a start builds that is slow to build the first time (the
    /// GPS stack, the Zwift peripheral manager) is built before the tap
    /// (`WorkoutRecorder.prepareStart`), so the work here only starts what is
    /// already built. The one start-latency number is tap → recording screen
    /// (`WorkoutStartLatencyTracker`).
    ///
    /// The correlation scope spans the whole workout, from this entry to
    /// `stop()`. It deliberately uses begin/end rather than the scoped helper:
    /// the interesting lines are emitted long after `start()` returns, from BLE
    /// delegate callbacks, GPS updates, and pedometer ticks that are not
    /// children of this call. `start()` can throw after the scope opens — an
    /// idle-guard bail, or a source that will not resolve — and a leaked scope
    /// would then tag every later line in the process with a workout that never
    /// began, so the scope is closed on any exit that is not a successful start.
    func start(
        sport: Sport,
        source: HRSource = .strap,
        intervalPlan: IntervalPlan? = nil,
        thresholds: [WorkoutThreshold] = [],
        route: Route? = nil
    ) throws {
        lifecycle.beginWorkoutCorrelation()
        var startCompleted = false
        defer { if !startCompleted { abandonFailedStart() } }
        debugLog("[Recorder.start] entry sport=\(sport.rawValue) source=\(source.rawValue) hasPlan=\(intervalPlan != nil) thresholds=\(thresholds.count) hasRoute=\(route != nil)")
        try guardStartablePhase()
        let effectiveSource = try resolveEffectiveSource(requested: source)
        let session = Self.makeStartingSession(sport: sport, provenance: makeStartProvenance(effectiveSource: effectiveSource))
        try beginPolarStreamingOrDefer(effectiveSource: effectiveSource, workoutId: session.id)
        applyStartParameters(thresholds: thresholds, route: route)
        bringUpRecording(session: session, sport: sport, effectiveSource: effectiveSource, intervalPlan: intervalPlan)
        startCompleted = true
    }

    /// A start that threw: close its correlation scope and drop its tap
    /// stamp, so neither tags nor measures a later start.
    private func abandonFailedStart() {
        lifecycle.endWorkoutCorrelation()
        services.workoutStartLatencyTracker.recordStartAbandoned()
    }

    private static func makeStartingSession(sport: Sport, provenance: DeviceProvenance?) -> HRVSession {
        var session = HRVSession(
            startDate: Date(),
            tags: [],
            sessionType: .workout,
            deviceProvenance: provenance
        )
        session.workoutMetadata = WorkoutMetadata(sport: sport)
        return session
    }

    /// Everything after the Polar stream starts: per-workout state, the phase
    /// flip, HR observation, the start cue, the broadcast, and the sensors.
    /// The Polar publisher has no data for a watch or none source, so only a
    /// strap start observes it; `currentHR` is then driven from the Watch
    /// bridge in the tick loop. The start cue's haptic and chime play here,
    /// and its speech goes to its own queue (`StartCueSpeaker`).
    private func bringUpRecording(session: HRVSession, sport: Sport, effectiveSource: HRSource, intervalPlan: IntervalPlan?) {
        resetPerWorkoutState(session: session, startDate: session.startDate, effectiveSource: effectiveSource)
        installAIContextProviders()
        lifecycle.phase = .recording
        if effectiveSource == .strap { ticker.observeHeartRate() }
        WorkoutStartCue.announceStart(sport: sport, haptics: services.hapticCuePlayer, speaker: services.startCueSpeaker)
        startZwiftBroadcastIfAllowed()
        resetGeocoding(services.roadGeocodingService)
        startSensorsAndTail(session: session, sport: sport, intervalPlan: intervalPlan)
    }

    private func startSensorsAndTail(session: HRVSession, sport: Sport, intervalPlan: IntervalPlan?) {
        resetCachedBaselinesAndLaunchBaselineTask(sport: sport)
        startLocationTracking(sport: sport)
        requestMotionAccessIfUndetermined(sport: sport)
        startPedometer(sport: sport)
        reconnectOrDisconnectSecondarySensors(sport: sport)
        persistRecordingStateOffMain(session: session, startDate: session.startDate, sport: sport)
        launchStartTailTask(sport: sport, startDate: session.startDate, intervalPlan: intervalPlan)
    }

    /// start() — phase guard. A second start while a workout records or finalizes (a Watch Start, a
    /// double tap) is refused. `.finished` and `.failed` mean the last
    /// workout's summary or error is still up; a start from a surface that
    /// does not dismiss it first (the Watch's Start, which
    /// `WatchWorkoutControl` lets through) goes ahead, and
    /// `applyStartParameters` clears the old summary once the start can no
    /// longer fail.
    func guardStartablePhase() throws {
        switch lifecycle.phase {
        case .idle, .finished, .failed:
            return
        case .recording, .finalizing:
            debugLog("[Recorder.start] BAIL — already recording (phase=\(lifecycle.phase))", level: .warning)
            throw WorkoutRecorderError.alreadyRecording
        }
    }

    /// start() — parameter capture, after every step that can throw, so a
    /// refused start (busy strap, a Polar throw) leaves the recorder's
    /// thresholds, route and last summary as they were. An accidental start
    /// still on that summary, unsaved, is left as the user leaving it
    /// (`discardNotArchived`).
    func applyStartParameters(thresholds: [WorkoutThreshold], route: Route?) {
        discardNotArchived()
        lifecycle.finishedSession = nil
        lifecycle.saveOutcome = nil
        coaching.thresholds = WorkoutThresholdWatch(thresholds: thresholds)
        routeGuidance.planned = route
        routeGuidance.savedRouteId = nil
        routeGuidance.wasAutoDetected = false
        routeGuidance.nextDetectionAtMeters = 0
        routeGuidance.places.reset()
        coaching.gradeMemo = nil
    }

    /// start() — the deferred tail task: diagnostics sampler, Watch workout
    /// session, interval plan, ticker.
    ///
    /// These steps run in a `Task { @MainActor }` after start() returns. None
    /// is needed for "the workout has started" (diagnostics sampler, watch
    /// bridge, ticker), so running them after it lets SwiftUI mount
    /// FitnessRecordingView first. It bails early on phase if the user
    /// already stopped the workout before the Task got to run.
    func launchStartTailTask(sport: Sport, startDate: Date, intervalPlan: IntervalPlan?) {
        let ledger = lifecycle
        ledger.startWork.pending.insert(.tail)
        Task { @MainActor [weak self] in
            defer { ledger.startWork.pending.remove(.tail) }
            self?.runStartTail(sport: sport, startDate: startDate, intervalPlan: intervalPlan)
        }
    }

    /// The tail task's body; does nothing once the workout has stopped.
    private func runStartTail(sport: Sport, startDate: Date, intervalPlan: IntervalPlan?) {
        guard case .recording = lifecycle.phase else { return }
        services.systemDiagnosticsManager.startSamplingDuringRecording(for: .workout)
        // The Watch runs its own HKWorkoutSession, for the keep-alive and the
        // dense (1 Hz) wrist HR forwarded back here if the strap drops.
        // Opening its app reaches it whether or not it was open; in legacy
        // mode the start message also goes out, as before.
        launchWatchApp(for: sport)
        if !settingsProvider().watchDisplayOnlyMode {
            watchBridge.startWatchWorkoutSession(sport: sport)
        }
        loadIntervalPlan(intervalPlan, startAt: startDate)
        ticker.startTicker()
    }

    /// Opens the Watch app for this workout (`WatchWorkoutLaunch`), off the
    /// start path: the answer only reaches the log.
    private func launchWatchApp(for sport: Sport) {
        let launch = services.watchWorkoutLaunch
        Task { @MainActor in _ = await launch.launch(for: sport) }
    }

}

// MARK: - File-scope helpers
//
// Each names no member of `WorkoutRecorder` and calls nothing on it, so
// none needs to be inside the type.

@MainActor
/// Reset reverse-geocoding state so the new workout starts with a clean
/// failure counter and no stale road context cached from a workout that
/// ended hours ago in a different town. Called inline: the reset only
/// writes the service's own main-actor state.
private func resetGeocoding(_ geocoding: RoadGeocodingService) {
    geocoding.reset()
}
