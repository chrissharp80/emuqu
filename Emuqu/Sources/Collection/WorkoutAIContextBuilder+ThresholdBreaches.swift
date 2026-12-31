// Threshold breaches during a workout: the live signals each threshold
// reads, the sport's FTP, and the per-tick breach counts.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutAIContextBuilder {
    /// Walk every user-declared threshold once per second, count up the
    /// breach duration when out-of-band, reset to 0 when back in. This is
    /// the state machine the AI coach reads to decide whether to interrupt
    /// the audiobook. We DON'T speak from here — the trigger engine owns
    /// the cooldown / cue policy.
    ///
    /// NL thresholds are evaluated by a separate AI path on a ~60s cadence
    /// (see `evaluateNaturalLanguageThresholds`); the per-tick breach state
    /// machine ignores them entirely.
    func updateThresholdBreaches(sport: Sport) {
        guard !coaching.thresholds.thresholds.isEmpty else { return }
        let signals = thresholdSignals(sport: sport)
        for threshold in coaching.thresholds.thresholds where threshold.metric != .naturalLanguage {
            applyBreachTick(threshold, signals: signals)
        }
    }

    /// Every metric a threshold can be declared against, sampled once per tick
    /// so N thresholds don't each recompute them.
    struct ThresholdSignals {
        let hrBPM: Int?
        let hrZone: Int?
        let powerWatts: Int?
        let ftpWatts: Int?
        let paceSecPerKm: Double?
        let alpha1: Double?
        let cadenceSPM: Double?
        let distanceMeters: Double
        let elapsedSec: Int?
        let elevationGainMeters: Double
        let gradePercent: Double?
    }

    /// Distance comes from the recorder's authoritative `motion.distanceMeters`
    /// (max of GPS / pedometer / foot-pod / PM5). Elapsed is the workout
    /// clock the user sees (`lifecycle.elapsedSeconds`, stopped while paused),
    /// nil before the session has a start date.
    ///
    /// Elevation uses the recorder's canonical motion-side accumulator
    /// so the threshold check sees the same number the live ticker
    /// and the AI snapshot do. The location-manager's GPS-altitude
    /// gain is an internal fallback signal for devices without a
    /// barometer; mixing the two sources here would have the
    /// threshold fire on numbers the user can't see in the UI.
    /// `currentGrade` is the same trailing ~100 m delta the AI context uses.
    private func thresholdSignals(sport: Sport) -> ThresholdSignals {
        let settings = settingsProvider()
        let hr = workoutHR.currentHR
        return ThresholdSignals(
            hrBPM: hr,
            hrZone: WorkoutGeometry.hrMaxZone(hr: hr, maxHR: settings.effectiveMaxHR),
            powerWatts: motion.powerWatts,
            ftpWatts: Self.sportFTP(for: sport, settings: settingsProvider()),
            paceSecPerKm: signals.currentPaceSecPerKm,
            alpha1: dfa.currentAlpha1,
            cadenceSPM: motion.cadenceStepsPerMin,
            distanceMeters: motion.distanceMeters,
            elapsedSec: lifecycle.sessionStartDate.map { _ in lifecycle.elapsedSeconds },
            elevationGainMeters: motion.elevationGainMeters,
            gradePercent: computeCurrentGradePercent()
        )
    }

    /// Running and cycling FTP are physiologically distinct, so a power
    /// threshold anchors to whichever the sport uses: running FTP is typically
    /// 5-15% higher than cycling FTP for the same person, because of the
    /// muscle-mass and weight-bearing differences.
    static func sportFTP(for sport: Sport, settings: UserSettings) -> Int? {
        switch sport {
        case .run, .trailRun, .walk, .hike, .treadmill: return settings.effectiveRunningFTP
        case .bike, .indoorBike: return settings.effectiveCyclingFTP
        default: return nil
        }
    }

    /// Advance one threshold's breach counter for this tick.
    ///
    /// Coming back inside the band resets the counter, so the user gets credit
    /// for self-correcting and a future breach starts fresh. A metric that
    /// isn't available right now (e.g. an HR threshold while the strap is
    /// silent) leaves the counter untouched — neither grow nor reset until we
    /// have signal again.
    private func applyBreachTick(_ threshold: WorkoutThreshold, signals: ThresholdSignals) {
        let breached = threshold.evaluate(
            hrBPM: signals.hrBPM, hrZone: signals.hrZone,
            powerWatts: signals.powerWatts, ftpWatts: signals.ftpWatts,
            paceSecPerKm: signals.paceSecPerKm, alpha1: signals.alpha1,
            cadenceSPM: signals.cadenceSPM, distanceMeters: signals.distanceMeters,
            elapsedSec: signals.elapsedSec, elevationGainMeters: signals.elevationGainMeters,
            gradePercent: signals.gradePercent
        )
        coaching.thresholds.record(threshold, breached: breached)
    }
}
