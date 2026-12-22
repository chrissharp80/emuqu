// Conversion between the wall clock and the pause-excluded clock samples are
// stamped on, and a workout's moving time.

import Foundation

extension WorkoutMetadata {
    /// The pause-excluded second, the clock of `WorkoutSample.offsetSec`, of a
    /// moment `wallClockSeconds` after the workout started: wall time minus
    /// the pauses that ended before it. A moment inside a pause maps to the
    /// second the pause began. Without recorded pauses the clocks agree.
    func activeOffset(forWallClockSeconds wallClockSeconds: Double) -> Int {
        var pausedBefore = 0.0
        for span in (pauseSpans ?? []).sorted(by: { $0.atElapsed < $1.atElapsed }) {
            let pauseStart = Double(span.atElapsed) + pausedBefore
            guard wallClockSeconds > pauseStart else { break }
            if wallClockSeconds < pauseStart + span.seconds { return span.atElapsed }
            pausedBefore += span.seconds
        }
        return Int(wallClockSeconds - pausedBefore)
    }

    /// The inverse of `activeOffset(forWallClockSeconds:)`: seconds after the
    /// workout started, on the wall clock, of the pause-excluded second
    /// `activeOffset` — the active second plus every pause that began before
    /// it. The second a pause began at maps to the start of that pause.
    func wallClockSeconds(forActiveOffset activeOffset: Int) -> Double {
        let pausedBefore = (pauseSpans ?? []).reduce(0.0) { total, span in
            span.atElapsed < activeOffset ? total + span.seconds : total
        }
        return Double(activeOffset) + pausedBefore
    }

    /// Seconds of the workout spent moving, the clock pace, calories and a
    /// TCX lap's timer time are measured on: the active time stored at save
    /// (`activeSeconds`), else the last per-second sample's
    /// offset (the ticker records none while paused), else
    /// `wallClockDuration` less the recorded pauses. Nil when neither is
    /// known.
    func movingSeconds(wallClockDuration: Double?) -> Double? {
        if let activeSeconds, activeSeconds > 0 { return activeSeconds }
        if let moving = totalDurationSec(), moving > 0 { return moving }
        guard let wallClockDuration else { return nil }
        let paused = (pauseSpans ?? []).reduce(0.0) { $0 + $1.seconds }
        return max(0, wallClockDuration - paused)
    }
}
