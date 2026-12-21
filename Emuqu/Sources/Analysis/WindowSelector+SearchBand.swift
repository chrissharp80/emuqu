// Where windows are looked for: the night's sleep boundaries, the search band within
// them, beat positions in time, and the adaptive window size.

import Foundation

extension WindowSelector {
    /// Resolved sleep boundaries for window selection. Every `…Ms` value
    /// except the two durations is a position on the series' own `t_ms`
    /// timeline (the same coordinates as `RRPoint.t_ms`), so the band, the
    /// windows and the relative position are all compared on one origin
    /// whatever the first beat's `t_ms` is.
    struct SleepBoundaries {
        let recordingStartMs: Int64
        let recordingEndMs: Int64
        let recordingDurationMs: Int64
        let actualSleepStartMs: Int64
        let actualSleepEndMs: Int64
        var actualSleepDurationMs: Int64 {
            actualSleepEndMs - actualSleepStartMs
        }

        /// Whole minutes from the first beat to `tMs`, for the logs.
        func minutesIntoRecording(_ tMs: Int64) -> Int64 {
            (tMs - recordingStartMs) / 60000
        }
    }

    /// Search band within the 30-70% sleep range.
    struct SearchBand {
        let startIdx: Int
        /// End index (exclusive)
        let endExclusive: Int
        let effectiveLimitEarlyMs: Int64
        let effectiveLimitLateMs: Int64
        var beatsInBand: Int {
            endExclusive - startIdx
        }
    }

    /// Resolve actual sleep start/end from optional HealthKit boundaries.
    ///
    /// `sleepStartMs` / `wakeTimeMs` arrive as **wall-clock** offsets from
    /// session start (callers compute `date.timeIntervalSince(startDate) *
    /// 1000`). The scan downstream is indexed in **cumulative-RR** time
    /// (`t_ms`), which STALLS across overnight BLE dropouts — every dropped
    /// beat advances wall time but not `t_ms`. So a wall-clock offset cannot be
    /// compared against `t_ms` directly.
    ///
    /// Treating the wall-clock
    /// wake as if it were `t_ms` and clamping it to the (shorter) `t_ms` span
    /// (`min(wake, recordingDurationMs)`) goes wrong: on any night with dropped beats the
    /// strap's true start→end span is longer than the `t_ms` span, so the wake
    /// boundary is truncated to the compressed end and the 30–70% search band
    /// drifts off the real deep-sleep window. The late-arriving Apple-sleep
    /// reanalysis (which re-runs this with the real boundaries) then lands on a
    /// different, usually higher-HRV window — the "score jumps up after I've
    /// already seen it" the user reports.
    ///
    /// So: translate the wall-clock boundaries onto the recording's own `t_ms`
    /// timeline via each beat's `wallClockMs`, so the band lands on the correct
    /// beats regardless of gaps. H10 internal recording carries no `wallClockMs`
    /// and has no gaps (the strap's own clock is continuous), so the translation
    /// is an identity there and behavior is unchanged on that path — and on any
    /// streaming night with no dropped beats.
    func resolveSleepBoundaries(
        points: [RRPoint],
        sleepStartMs: Int64?,
        wakeTimeMs: Int64?
    ) -> SleepBoundaries? {
        guard let firstPoint = points.first, let lastPoint = points.last else { return nil }
        let recordingStartMs = firstPoint.t_ms
        let recordingEndMs = lastPoint.t_ms
        let recordingDurationMs = recordingEndMs - recordingStartMs

        let actualSleepStartMs: Int64 = sleepStartMs
            .map { max(recordingStartMs, tMsPosition(forWallElapsed: $0, in: points)) } ?? recordingStartMs

        let actualSleepEndMs = sleepEnd(
            wakeTimeMs: wakeTimeMs, points: points,
            after: actualSleepStartMs, recordingEndMs: recordingEndMs
        )
        return SleepBoundaries(
            recordingStartMs: recordingStartMs,
            recordingEndMs: recordingEndMs,
            recordingDurationMs: recordingDurationMs,
            actualSleepStartMs: actualSleepStartMs,
            actualSleepEndMs: actualSleepEndMs
        )
    }

    /// A wake boundary that lands at or before the sleep start is unusable —
    /// fall back to the end of the recording rather than an inverted band.
    private func sleepEnd(
        wakeTimeMs: Int64?,
        points: [RRPoint],
        after actualSleepStartMs: Int64,
        recordingEndMs: Int64
    ) -> Int64 {
        guard let wake = wakeTimeMs else { return recordingEndMs }
        let wakeTMs = tMsPosition(forWallElapsed: wake, in: points)
        return wakeTMs > actualSleepStartMs ? min(wakeTMs, recordingEndMs) : recordingEndMs
    }

    /// Map a wall-clock offset (ms from session start) onto the recording's
    /// cumulative-RR (`t_ms`) timeline, as a `t_ms` position: the `t_ms` of
    /// the first beat received at or after that moment (the last beat when
    /// none is). A beat's moment is its `wallClockMs` (milliseconds since the
    /// stream, i.e. the session, started: the offset's clock), or, for a beat
    /// without one, its `t_ms`: an H10 internal-recording beat is gapless and
    /// counts from session start, which is how `DataSourceSelector` aligns
    /// the two in a strap and stream composite night. Each beat is read on its
    /// own, so a night mixing the two maps correctly whichever comes first.
    /// When no beat carries a wall clock (internal recording alone), the
    /// offset itself is the position, so this is a no-op on that path.
    func tMsPosition(forWallElapsed wallElapsedMs: Int64, in points: [RRPoint]) -> Int64 {
        guard let last = points.last, points.contains(where: { $0.wallClockMs != nil }) else { return wallElapsedMs }
        let match = points.first { ($0.wallClockMs ?? $0.t_ms) >= wallElapsedMs }
        return match?.t_ms ?? last.t_ms
    }

    /// Find the index range for the 30-70% sleep band, clamped to recording boundaries.
    func findSearchBand(
        points: [RRPoint],
        boundaries: SleepBoundaries
    ) -> SearchBand? {
        let limitEarlyMs = boundaries.actualSleepStartMs + Int64(Double(boundaries.actualSleepDurationMs) * config.minRelativePosition)
        let limitLateMs = boundaries.actualSleepStartMs + Int64(Double(boundaries.actualSleepDurationMs) * config.maxRelativePosition)
        let effectiveLimitEarlyMs = max(boundaries.recordingStartMs, limitEarlyMs)
        let effectiveLimitLateMs = min(boundaries.recordingEndMs, limitLateMs)

        guard let startIdx = points.firstIndex(where: { $0.t_ms >= effectiveLimitEarlyMs }),
              let endInclusive = points.lastIndex(where: { $0.t_ms <= effectiveLimitLateMs }),
              endInclusive >= startIdx else { return nil }

        return SearchBand(
            startIdx: startIdx,
            endExclusive: endInclusive + 1,
            effectiveLimitEarlyMs: effectiveLimitEarlyMs,
            effectiveLimitLateMs: effectiveLimitLateMs
        )
    }

    /// Compute adaptive window size based on available beats.
    /// - Parameters:
    ///   - beatsAvailable: Number of beats in the search region.
    ///   - compact: When `true`, uses a tighter strategy for full-recording scans
    ///              (÷3 threshold, 40% fallback) vs band scans (÷2 threshold, 60% fallback).
    func computeAdaptiveWindowSize(beatsAvailable: Int, compact: Bool = false) -> (windowSize: Int, stepSize: Int) {
        let target = config.beatsPerWindow
        let minimum = 120
        let windowSize: Int = if beatsAvailable >= target {
            target
        } else if compact {
            beatsAvailable >= minimum * 3 ? beatsAvailable / 3 : max(60, (beatsAvailable * 2) / 5)
        } else {
            beatsAvailable >= minimum * 2 ? beatsAvailable / 2 : max(60, (beatsAvailable * 3) / 5)
        }
        return (windowSize, max(10, windowSize / 10))
    }
}
