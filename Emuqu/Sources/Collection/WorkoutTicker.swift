import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

/// The once-per-second loop that drives a live workout: reading the sensors,
/// arbitrating between heart-rate sources, accruing the auto-pause counters,
/// updating the live metrics the UI shows, and taking the incremental backups
/// that make a crash recoverable.
///
/// Owned by the recorder and built once. It owns the tick timer and the
/// strap-HR observation; the timer captures `[weak self]` and the
/// observation holds the ticker weakly (`ObservationLoop`), so neither keeps
/// it alive and both no-op once it is gone.
@MainActor
final class WorkoutTicker {
    let core: RecordingCore
    let services: WorkoutServices
    let settingsProvider: @MainActor () -> UserSettings
    let lifecycle: WorkoutLifecycle
    let workoutHR: WorkoutHR
    let motion: WorkoutMotion
    let dfa: LiveDFAAnalyzer
    let intervalController: IntervalController
    let routeGuidance: WorkoutRouteGuidance
    let sensors: WorkoutSensors
    let capture: WorkoutCapture
    let signals: WorkoutLiveSignals
    let coaching: WorkoutCoachingInputs
    let voiceCoach: WorkoutVoiceCoach
    let aiContext: WorkoutAIContextBuilder
    let pauseControl: WorkoutPauseControl

    var tickTimer: Timer?
    var hrSubscription: ObservationHandle?

    /// The one writer of the crash backups, for the ticker's lifetime: jobs
    /// land in the order queued, a save's discard included, and each
    /// outcome comes back here (`noteBackupOutcome`).
    lazy var backupWriter = WorkoutBackupWriter(
        targets: WorkoutBackupWriter.Targets(
            rawBackup: core.rawBackup, trackBackup: services.workoutTrackBackup, cloudSyncManager: core.cloudSyncManager
        ),
        onOutcome: { [weak self] in self?.noteBackupOutcome($0) }
    )

    init(
        core: RecordingCore, services: WorkoutServices, settingsProvider: @escaping @MainActor () -> UserSettings,
        lifecycle: WorkoutLifecycle, workoutHR: WorkoutHR, motion: WorkoutMotion, dfa: LiveDFAAnalyzer,
        intervalController: IntervalController, routeGuidance: WorkoutRouteGuidance, sensors: WorkoutSensors,
        capture: WorkoutCapture, signals: WorkoutLiveSignals, coaching: WorkoutCoachingInputs,
        voiceCoach: WorkoutVoiceCoach, aiContext: WorkoutAIContextBuilder, pauseControl: WorkoutPauseControl
    ) {
        (self.core, self.services, self.settingsProvider) = (core, services, settingsProvider)
        (self.lifecycle, self.workoutHR, self.motion, self.dfa) = (lifecycle, workoutHR, motion, dfa)
        (self.intervalController, self.routeGuidance, self.sensors) = (intervalController, routeGuidance, sensors)
        (self.capture, self.signals, self.coaching) = (capture, signals, coaching)
        (self.voiceCoach, self.aiContext, self.pauseControl) = (voiceCoach, aiContext, pauseControl)
    }

    /// The paired Watch: the source of the Watch-routed strap beats and the
    /// wrist HR, and where the live state is pushed.
    var watchBridge: WatchConnectivityBridge { services.watchConnectivityBridge }
}

extension WorkoutTicker {
    /// No tick batching. A tick fires `lifecycle.elapsedSeconds`,
    /// and inside `incrementalBackupTick` `workoutHR.beatCount` plus
    /// motion fields when fresh samples land, but SwiftUI's runloop-level
    /// coalescing means N observable assignments in one
    /// `Task { @MainActor }` block produce ONE body re-eval, not N.
    /// So the user-visible cost on
    /// iPhone 12+ is one body eval per tick, dominated by the
    /// body's own work, not by the number of properties written. Hand-rolled
    /// batching — writing to `@ObservationIgnored` storage and publishing once
    /// at the end of the tick — would buy nothing measurable and risk subtle
    /// race conditions on a 1 Hz path.
    ///
    /// Without the explicit run-loop mode the elapsed clock can freeze
    /// for tens of seconds, because `Timer.scheduledTimer(withTimeInterval:repeats:)`
    /// adds the timer to the current run loop in `.default` mode, and
    /// `.default` is PAUSED while the user is interacting with the UI
    /// (scrolling, holding the Hold-to-end button, etc.). Use
    /// `Timer(timeInterval:repeats:block:)` and add it explicitly in
    /// `.common` mode so the timer continues firing during UI tracking.
    ///
    /// Starting the ticker starts a workout, so the wrist-HR and pedometer
    /// row markers begin empty.
    /// Source: https://www.hackingwithswift.com/articles/117/the-ultimate-guide-to-timer
    func startTicker() {
        tickTimer?.invalidate()
        signals.hrFromWrist = false
        capture.wristHROffsets = []
        capture.pedometerOffsets = []
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.runTick()
            }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    /// One 1 Hz tick of the recording loop.
    ///
    /// Auto-pause / auto-resume is evaluated BEFORE elapsed gets bumped so a
    /// pause that fires on this very tick doesn't still advance the clock by
    /// one. Tick work (samples, live broker, watch push) still runs while
    /// paused — we want the Watch to see "paused" state and for the AI context
    /// to know — but `incrementalBackupTick` itself skips sample-append when
    /// paused.
    ///
    /// The clock is the wall clock less the pauses
    /// (`PauseTimeline.activeSeconds`), not a count of ticks: a repeating
    /// `Timer` does not replay the fires it missed while the app was
    /// suspended (a locked phone with no sensor keeping it awake) or the main
    /// actor was busy, and counting ticks would lose that time from the workout. It
    /// moves at least one second a tick, so every tick's sample has an offset
    /// of its own; after a gap it jumps to the real time, and the seconds in
    /// the gap have no sample, as none was taken.
    private func runTick() {
        guard case .recording = lifecycle.phase else { return }
        evaluateAutoPauseResume()
        if !lifecycle.isPaused {
            let wallActive = lifecycle.sessionStartDate.map {
                lifecycle.pauseTimeline.activeSeconds(sessionStart: $0, now: Date())
            } ?? 0
            lifecycle.elapsedSeconds = max(lifecycle.elapsedSeconds + 1, wallActive)
        } else {
            pauseControl.notePausedMotion(at: Date())
        }
        incrementalBackupTick()
    }

    /// Look at the current movement signals and decide whether to
    /// auto-pause or auto-resume. Runs every tick while recording.
    func evaluateAutoPauseResume() {
        guard let sport = lifecycle.currentSession?.sport else { return }
        if !lifecycle.isPaused {
            accrueStationaryAndMaybeAutoPause(sport: sport)
        } else if lifecycle.autoPaused {
            accrueMovingAndMaybeAutoResume(sport: sport)
        }
    }

    /// Signal precedence for "stopped":
    ///   1. GPS-sport + CoreLocation `.speed` < 0.3 m/s (1 km/h floor).
    ///      Negative speed = no fix / invalid — treated as unknown rather
    ///      than "stopped" so we don't pause during a GPS warm-up at the
    ///      start of a run.
    ///   2. Indoor-sport + cadence == 0 (treadmill stop, stationary
    ///      bike coast), read through `indoorCadence`: the pedometer keeps
    ///      its last cadence when CoreMotion stops sending one, so a
    ///      pedometer cadence whose step count has stopped moving reads as
    ///      0. nil cadence (too early to read) is NOT stopped — avoids a
    ///      spurious auto-pause in the first few seconds.
    private func isStopped(sport: Sport) -> Bool {
        guard sport.usesGPS else {
            guard let cadence = indoorCadence(sport: sport) else { return false }
            return cadence <= 1
        }
        let speed = sensors.location.currentLocation?.speed ?? -1
        guard speed >= 0 else { return false }
        return speed < 0.3
    }

    /// Signal precedence for "moving again" (auto-resume only, and
    /// only when we paused ourselves — manual pause stays put):
    ///   - GPS speed ≥ 0.8 m/s (slow walk), or cadence ≥ 60 spm indoors.
    private func isMovingAgain(sport: Sport) -> Bool {
        guard sport.usesGPS else {
            guard let cadence = indoorCadence(sport: sport) else { return false }
            return cadence >= 60
        }
        return (sensors.location.currentLocation?.speed ?? -1) >= 0.8
    }

    /// Seconds without a new pedometer step after which the pedometer's
    /// cadence is taken as stale. CoreMotion sends updates every few seconds
    /// while steps accrue.
    private static let pedometerCadenceStaleSeconds: TimeInterval = 6

    /// The live cadence for the indoor auto-pause rules. `WorkoutPedometer`
    /// only overwrites its cadence when CoreMotion supplies one, so after a
    /// treadmill stop the last walking cadence stays in place. For a
    /// pedometer sport whose cadence is the pedometer's (no foot pod), a step
    /// count unchanged for `pedometerCadenceStaleSeconds` reads as cadence 0.
    /// Records the step count each tick to tell when it last moved.
    private func indoorCadence(sport: Sport) -> Double? {
        let steps = sensors.pedometer.stepCount
        let now = Date()
        if steps != sensors.lastPedometerStepAdvance.count {
            sensors.lastPedometerStepAdvance = (steps, now)
        }
        guard let cadence = motion.cadenceStepsPerMin else { return nil }
        guard WorkoutSessionLifecycle.pedometerSports.contains(sport),
              sensors.footPod.currentCadenceStepsPerMin(now: now) == nil,
              let advancedAt = sensors.lastPedometerStepAdvance.at,
              now.timeIntervalSince(advancedAt) > Self.pedometerCadenceStaleSeconds
        else { return cadence }
        return 0
    }

    private func accrueStationaryAndMaybeAutoPause(sport: Sport) {
        if pauseControl.autoPause.accrueStationary(isStopped: isStopped(sport: sport)) {
            pauseControl.pause(isAuto: true)
        }
    }

    private func accrueMovingAndMaybeAutoResume(sport: Sport) {
        if pauseControl.autoPause.accrueMoving(isMoving: isMovingAgain(sport: sport)) {
            pauseControl.resume()
        }
    }

    func stopTicker() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    /// Feed any newly-arrived RR points into the live DFA analyzer. The
    /// Polar streaming buffer grows as beats arrive; we only hand the new
    /// slice to the DFA each tick to avoid reprocessing the whole session.
    ///
    /// Why derive HR from RR here instead of subscribing to
    /// StrapLinkState.currentHeartRate: the strap broadcasts HR on a
    /// separate BLE service from RR. That HR publisher is flaky — drops
    /// silently, doesn't republish when the value is unchanged. Users see
    /// this during overnight recordings ("beats stacking but the HR
    /// number never refreshes"). The RR stream is what we depend on for
    /// analysis anyway, so deriving HR = 60000/rr_ms from the most recent
    /// beats gives a display that tracks the actual data.
    ///
    /// The live snapshot only feeds the AI assistant,
    /// so the per-tick build is skipped when the assistant is off (matches
    /// the geocode gate in `refreshEnvironmentContextIfNeeded`).
    ///
    /// The strap buffer is read only for a strap workout: a stopped stream
    /// keeps its points, so for a Watch or no-HR workout it may hold a
    /// previous session's beats, which must not be backed up, counted or
    /// turned into heart rate under this workout's id.
    func incrementalBackupTick() {
        let buffer = WorkoutRRMerge.liveStrapBuffer(source: lifecycle.activeHRSource, streaming: core.strapStream.streamedRRPoints)
        workoutHR.beatCount = buffer.count

        runIncrementalBackup(buffer: buffer)
        ingestStrapBeatsAndDeriveHR(buffer: buffer)
        adoptStrapHeartRateReading()
        consumeWatchRoutedStrapFallback()
        arbitrateHRSource()
        mirrorMotionAndPowerSensors()
        updateLivePace()
        capturePerSecondSample()
        if settingsProvider().enableAIAssistant {
            publishLiveWorkoutSnapshot()
        }
        if let sport = lifecycle.currentSession?.sport {
            runSportScopedTickWork(sport: sport)
        }
        advanceIntervalPlanUnlessPaused()
    }

    /// Advance the interval plan (if any). Transitions fire via the
    /// controller's onStepChange hook wired in start(). Not while paused:
    /// a step must not advance or be announced during a rest stop.
    private func advanceIntervalPlanUnlessPaused() {
        guard !lifecycle.isPaused else { return }
        _ = intervalController.tick(totalDistanceMeters: motion.distanceMeters)
    }

    /// The half of the tick that needs a sport: Watch push, threshold
    /// breaches, route detection, Zwift, AI environment, voice coach.
    ///
    /// Threshold-breach durations update FIRST so the context the voice coach
    /// gets reflects the right "we've been over the line for N seconds" state.
    /// This is what powers the ambient-coach experience: the user pre-set
    /// "don't exceed 135 bpm for 30s", and we maintain a per-threshold counter
    /// that increments while breached and resets the moment the metric is back
    /// inside.
    private func runSportScopedTickWork(sport: Sport) {
        // Push a live state snapshot to the paired Watch (no-op if unpaired).
        pushLiveStateToWatch(sport: sport)
        aiContext.updateThresholdBreaches(sport: sport)
        attemptRouteDetectionIfEligible(sport: sport)
        pushZwiftBroadcasterUpdate()
        refreshEnvironmentContextIfNeeded(sport: sport)
        refreshPlaceMemory(sport: sport)
        tickVoiceCoach(sport: sport)
    }
}
