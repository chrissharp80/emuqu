// The live figures the tiles print: distance, elevation, cadence, pace,
// heart rate, the running tally and METs, each as a formatted string.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessRecordingView {
    // Live-view metric helpers. Each returns a formatted String (or nil to
    // hide the caption); never a forced "—" when the underlying data is
    // genuinely absent.

    var distanceLabel: String {
        units.formatDistance(meters: recorder.motion.distanceMeters)
    }

    var elevationLabel: String {
        units.formatElevation(meters: recorder.motion.elevationGainMeters)
    }

    var cadenceCaption: String? {
        guard let c = recorder.motion.cadenceStepsPerMin, c > 0 else { return nil }
        return String(localized: "\(Int(c.rounded())) spm", bundle: LanguageManager.appBundle)
    }

    /// The live pace (`WorkoutRecorder.currentPaceSecPerKm`), the same value
    /// the Watch, the coach and the samples get. "—" while paused, stopped or
    /// not yet measured, never a stale number.
    var currentPaceLabel: String {
        guard let pace = recorder.currentPaceSecPerKm else { return "—" }
        return units.formatPace(secondsPerMeter: pace / 1000) ?? "—"
    }

    /// Overall avg pace = duration ÷ distance. Shown as the tile caption so
    /// the "Pace" tile tells you both "right now" (big) and "for the whole
    /// workout so far" (small).
    var avgPaceCaption: String? {
        guard recorder.motion.distanceMeters > WorkoutFigureMinimums.livePaceMeters,
              TimeInterval(recorder.lifecycle.elapsedSeconds) > WorkoutFigureMinimums.paceSeconds else { return nil }
        return units.formatPace(
            elapsedSec: recorder.lifecycle.elapsedSeconds,
            distanceMeters: recorder.motion.distanceMeters
        ).map { String(localized: "avg \($0)", bundle: LanguageManager.appBundle) }
    }

    /// Average HR over the captured samples. Live-computed so it reflects
    /// "the workout so far" not the current-beat number on the hero card.
    var avgHRLabel: String {
        guard let mean = liveTally.sessionAverageHR else { return "—" }
        return "\(Int(mean.rounded()))"
    }

    /// The recorder's live trend tally (`WorkoutLiveTrends.Tally`), brought up
    /// to its sample buffer: kept as the buffer grows, so a tick does not
    /// rescan every sample. Reading the buffer here keeps the tiles observing
    /// it as before.
    var liveTally: WorkoutLiveTrends.Tally {
        recorder.capture.syncedLiveTrends()
    }

    var peakHRCaption: String? {
        guard recorder.workoutHR.peakHR > 0 else { return nil }
        return String(localized: "peak \(recorder.workoutHR.peakHR)", bundle: LanguageManager.appBundle)
    }

    var currentMETs: Double? {
        recorder.samplesView.last?.mets
    }
}
