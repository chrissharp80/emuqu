// Clearing the per-workout state, clock and pause state before a start.

import CoreMotion
import Foundation
import UIKit

extension WorkoutSessionLifecycle {
    /// start() — per-workout state resets.
    func resetPerWorkoutState(session: HRVSession, startDate: Date, effectiveSource: HRSource) {
        lifecycle.activeHRSource = effectiveSource

        lifecycle.currentSession = session
        lifecycle.sessionStartDate = startDate
        lifecycle.startWork = StartWorkLedger(pending: [])
        capture.collectedPoints = []
        resetClockAndPauseState()
        workoutHR.reset()
        capture.lastIngestedPointCount = 0
        capture.workoutSamples = []
        capture.sampleHeadTrimmed = false
        signals.livePace.reset()
        sensors.footPodOdometer = FootPodOdometer()
        capture.power = WorkoutPowerTally()
        capture.distanceAtEarlyStop = nil
        motion.powerWatts = nil
        motion.footPodActive = false
        signals.lastStrapHRAt = nil
        dfa.reset(sessionStart: startDate)
        voiceCoach.reset()
    }

    /// The pause flags too: a workout stopped while paused left them set, and
    /// the next one started paused, its clock frozen.
    private func resetClockAndPauseState() {
        lifecycle.elapsedSeconds = 0
        lifecycle.isPaused = false
        lifecycle.autoPaused = false
        lifecycle.pausedMotion = PausedMotionLedger()
        lifecycle.pauseTimeline = PauseTimeline()
        lifecycle.deviceBackupArmedAt = nil
        lifecycle.liveSnapshotAtStop = nil
        // A workout that ended standing still must not carry its stationary
        // count into this one and auto-pause on the first still tick.
        pauseControl.autoPause.reset()
    }
}
