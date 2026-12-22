// Recent split paces and the current grade, read from the workout's track.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutAIContextBuilder {
    /// Pull the last few per-split paces out of the captured sample series.
    /// Used to detect pace-vs-HR mismatches in the trigger engine. Index 0
    /// = most recent split.
    ///
    /// Computed on the fly from the sample stream: the series is divided into
    /// non-overlapping 1 km chunks using cumulative distance, and the average
    /// pace of the last up-to-3 completed chunks is returned. The chunks are
    /// kept as the buffer grows (`WorkoutLiveTrends.Tally.kilometreChunks`).
    func recentSplitPacesSecPerKm() -> [Double] {
        capture.syncedLiveTrends().kilometreChunks.suffix(3).reversed().compactMap { chunk in
            let dist = chunk.distEnd - chunk.distStart
            let dur = Double(chunk.tEnd - chunk.tStart)
            guard dist > 0, dur > 0 else { return nil }
            return dur / (dist / 1_000)
        }
    }

    /// Estimate current grade from the tail end of the captured track. Uses
    /// the most recent ~100 m of cumulative distance and its elevation delta
    /// (`gradeWindowRise`). Returns nil when the window doesn't cover enough
    /// ground; a rise under the 2 m noise floor reads as flat.
    ///
    /// `track.last` is always non-nil past the count guard.
    /// Optional binding is used for the refactor-spec "zero magic" rule rather
    /// than a force-unwrap.
    ///
    /// A tick reads the grade several times (the coach context, the live
    /// snapshot, the threshold signals, the grade-adjusted pace); it is worked
    /// out once per new fix or barometer sample (`coaching.gradeMemo`) and
    /// read back until the next.
    func computeCurrentGradePercent() -> Double? {
        guard let location = sensors.startedLocation else { return nil }
        let key = WorkoutCoachingInputs.GradeMemo.Key(
            fixCount: location.track.count,
            lastFixAt: location.track.last?.timestamp,
            baroCount: location.barometricSamples.count
        )
        if let memo = coaching.gradeMemo, memo.key == key { return memo.grade }
        let grade = gradeFromTrack(location)
        coaching.gradeMemo = WorkoutCoachingInputs.GradeMemo(key: key, grade: grade)
        return grade
    }

    /// The grade over the trailing window of the track as it stands.
    private func gradeFromTrack(_ location: WorkoutLocationManager) -> Double? {
        let track = location.track
        guard track.count >= 2 else { return nil }
        let window = WorkoutGeometry.trailingGradeWindow(track: track)
        guard window.meters >= 50 else { return nil }   // too short to trust
        guard let endFix = track.last else { return nil }
        let rise = gradeWindowRise(from: track[window.startIdx], to: endFix)
        // Ignore altitude deltas below the known jitter floor so flat
        // segments don't report "+2.3% grade" from GPS noise.
        guard abs(rise) >= 2.0 else { return 0 }
        return (rise / window.meters) * 100.0
    }

    /// Altitude change across the grade window. From the barometer when it
    /// has a sample at or before the window's first fix (about ±0.5 m, the
    /// source the elevation gain uses), measured to its newest sample.
    /// Otherwise from the two GPS fixes, whose altitude swings ±5–10 m each,
    /// so a single noisy fix would read as several percent of grade.
    private func gradeWindowRise(from startFix: CLLocation, to endFix: CLLocation) -> Double {
        let baro = sensors.location.barometricSamples
        guard let startBaro = baro.last(where: { $0.timestamp <= startFix.timestamp }),
              let endBaro = baro.last else { return endFix.altitude - startFix.altitude }
        return endBaro.altitudeMeters - startBaro.altitudeMeters
    }
}
