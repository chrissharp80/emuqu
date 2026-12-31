// One RR interval as recorded, and the beat-end and median heart rate read
// from a list of them.

import Foundation

/// A single RR interval point
struct RRPoint: Codable, Hashable {
    /// Start timestamp in milliseconds since session start (cumulative from RR intervals)
    let t_ms: Int64
    /// RR interval duration in milliseconds
    let rr_ms: Int
    /// Milliseconds since the stream started, read from the wall clock when
    /// this RR was received (for gap detection; unlike `t_ms` it does not
    /// drift after BLE drops). Only populated during streaming mode; nil for
    /// H10 internal recording.
    let wallClockMs: Int64?
    /// Heart rate calculated by the device (bpm)
    /// Only populated during streaming mode (from Polar H10 sensor); nil for internal recording
    let hr: Int?
    /// True when the sensor's quality gate removed one or more intervals
    /// right before this beat (`StrapPPIFilter`), so it is not adjacent to
    /// the beat before it in the series and no successive difference is
    /// taken across the pair (Task Force 1996; `TimeDomainAnalyzer.isAdjacentBeat`).
    /// Nil otherwise, and then not encoded, so a beat without it is stored
    /// and synced exactly as before and an older build ignores the key.
    let followsRemovedBeat: Bool?

    /// Whether `followsRemovedBeat` is set.
    var isAfterRemovedBeat: Bool {
        followsRemovedBeat == true
    }

    /// The same beat moved `offsetMs` later on both the session clock and the
    /// wall clock — how a child segment is re-based onto its parent's timeline
    /// when two recordings are merged.
    func shifted(by offsetMs: Int64) -> RRPoint {
        retimed(t_ms: t_ms + offsetMs, wallClockMs: wallClockMs.map { $0 + offsetMs })
    }

    /// The same beat at other times. Every copy that moves a beat goes through
    /// this, so its heart rate and `followsRemovedBeat` are never dropped.
    func retimed(t_ms newTMs: Int64, wallClockMs newWallClockMs: Int64?) -> RRPoint {
        RRPoint(t_ms: newTMs, rr_ms: rr_ms, wallClockMs: newWallClockMs, hr: hr, followsRemovedBeat: isAfterRemovedBeat)
    }

    /// Whether this RR interval falls within the physiologically valid range
    var isPhysiologicallyValid: Bool {
        HRVConstants.RRInterval.isValid(rr_ms)
    }

    /// Legacy initializer (for backwards compatibility with H10 internal recording)
    init(t_ms: Int64, rr_ms: Int) {
        self.t_ms = t_ms
        self.rr_ms = rr_ms
        wallClockMs = nil
        hr = nil
        followsRemovedBeat = nil
    }

    /// Full initializer with wall-clock timestamp (for streaming mode).
    /// `followsRemovedBeat` false is stored as nil (not encoded).
    init(t_ms: Int64, rr_ms: Int, wallClockMs: Int64?, hr: Int? = nil, followsRemovedBeat: Bool = false) {
        self.t_ms = t_ms
        self.rr_ms = rr_ms
        self.wallClockMs = wallClockMs
        self.hr = hr
        self.followsRemovedBeat = followsRemovedBeat ? true : nil
    }

    /// End timestamp (start + duration)
    var endMs: Int64 {
        t_ms + Int64(rr_ms)
    }

    /// Gap between wall-clock time and cumulative RR time (indicates dropped data)
    /// Positive value = wall clock is ahead = data was likely dropped
    /// Only meaningful for streaming data with wallClockMs populated
    var clockDriftMs: Int64? {
        guard let wallClock = wallClockMs else { return nil }
        return wallClock - t_ms
    }
}

extension [RRPoint] {
    /// When the last beat ended, counted from `start`: its recorded clock,
    /// else its beat clock (`RRPoint.exportTimeMs`), plus its interval (for a
    /// streamed beat, its batch's arrival, not `BeatTimeline.endMs`). `t_ms`
    /// alone stops at every streaming dropout, so by it a streamed night ended that many
    /// minutes early; an internal recording's beats carry no wall clock and
    /// their `t_ms` is the real clock already. Nil without beats.
    func lastBeatEnd(after start: Date) -> Date? {
        guard let last else { return nil }
        return start.addingTimeInterval(TimeInterval(last.exportTimeMs + Int64(last.rr_ms)) / 1000.0)
    }

    /// Smoothed heart rate: the bpm of these beats' median interval, rounded
    /// to the nearest beat. Raw rr_ms swings with normal RR variation (one
    /// beat might read 48 or 92 from the same heart rate); the median of the
    /// last few reads like a real heart rate. The one rule for the live
    /// display and the post-workout recovery readings. Beats without a
    /// positive interval are left out; nil when none is left.
    var medianHeartRateBPM: Int? {
        let intervals = compactMap { $0.rr_ms > 0 ? Double($0.rr_ms) : nil }.sorted()
        guard !intervals.isEmpty else { return nil }
        let mid = intervals.count / 2
        let median = intervals.count.isMultiple(of: 2) ? (intervals[mid - 1] + intervals[mid]) / 2 : intervals[mid]
        return Int((60_000.0 / median).rounded())
    }
}
