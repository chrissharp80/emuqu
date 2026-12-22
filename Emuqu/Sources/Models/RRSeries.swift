// A recording's RR intervals with its start date: its duration, gaps, data loss
// and the conversion between beat positions and clock time.

import Foundation

/// A series of RR intervals
struct RRSeries: Codable {
    let points: [RRPoint]
    let sessionId: UUID
    let startDate: Date

    /// Total duration from first to last beat end (based on cumulative RR intervals)
    var durationMs: Int64 {
        guard let first = points.first, let last = points.last else { return 0 }
        return last.endMs - first.t_ms
    }

    /// Duration in minutes
    var durationMinutes: Double {
        Double(durationMs) / 60000.0
    }

    /// Whether this series has wall-clock timestamps (streaming mode)
    var hasWallClockTimestamps: Bool {
        points.first?.wallClockMs != nil
    }

    /// Actual wall-clock duration (for streaming mode with wall-clock timestamps)
    /// Returns nil if wall-clock timestamps aren't available
    var wallClockDurationMs: Int64? {
        guard let firstWall = points.first?.wallClockMs,
              let lastWall = points.last?.wallClockMs else { return nil }
        return lastWall - firstWall
    }

    /// Estimated share of the recording, in percent, that was never received:
    /// the real-clock time no beat accounts for (`BeatTimeline.unreceivedMs`)
    /// over the real-clock span. The beat clock `durationMs` leaves out a
    /// Verity Sense's rejected intervals as well as dropouts, so it is not
    /// what is set against the span: that would count every rejected
    /// interval as lost. Nil without wall-clock timestamps.
    var estimatedDataLossPercent: Double? {
        guard hasWallClockTimestamps else { return nil }
        let spanMs = BeatTimeline.spanMs(points)
        guard spanMs > 0 else { return nil }
        return Double(BeatTimeline.unreceivedMs(points)) / Double(spanMs) * 100.0
    }

    /// Find gaps in the data where wall-clock time advanced more than expected
    /// A gap is detected when wall-clock drift increases significantly between consecutive points
    /// - Parameter thresholdMs: Minimum gap size to report (default 2000ms = 2 seconds)
    /// - Returns: Array of (startIndex, endIndex, gapDurationMs) for each detected gap
    func detectGaps(thresholdMs: Int64 = 2000) -> [(startIndex: Int, endIndex: Int, gapDurationMs: Int64)] {
        guard hasWallClockTimestamps, points.count > 1 else { return [] }
        var gaps: [(startIndex: Int, endIndex: Int, gapDurationMs: Int64)] = []
        for i in 1 ..< points.count {
            guard let gap = gapMs(endingAt: i), gap >= thresholdMs else { continue }
            gaps.append((startIndex: i - 1, endIndex: i, gapDurationMs: gap))
        }
        return gaps
    }

    /// Wall-clock time between sample `i-1` and `i` minus the RR interval that
    /// should account for it. Nil when either sample lacks a wall clock.
    private func gapMs(endingAt i: Int) -> Int64? {
        guard let prevWall = points[i - 1].wallClockMs,
              let currWall = points[i].wallClockMs else { return nil }
        return (currWall - prevWall) - Int64(points[i - 1].rr_ms)
    }

    /// Get the absolute timestamp for a point at a given index
    /// Uses cumulative RR time (t_ms) - accurate for H10 internal recording
    /// For streaming mode with gaps, use absoluteTimeWallClock() instead
    /// - Parameter index: Index of the RR point
    /// - Returns: Absolute Date for when this beat occurred
    func absoluteTime(at index: Int) -> Date? {
        guard index >= 0, index < points.count else { return nil }
        let point = points[index]
        return startDate.addingTimeInterval(TimeInterval(point.t_ms) / 1000.0)
    }

    /// Get the absolute timestamp using wall-clock time (streaming mode)
    /// This is more accurate than cumulative RR time when data gaps occurred
    /// Falls back to cumulative RR time if wall-clock not available
    /// - Parameter index: Index of the RR point
    /// - Returns: Absolute Date for when this beat was received
    func absoluteTimeWallClock(at index: Int) -> Date? {
        guard index >= 0, index < points.count else { return nil }
        let point = points[index]
        if let wallClock = point.wallClockMs {
            return startDate.addingTimeInterval(TimeInterval(wallClock) / 1000.0)
        }
        return startDate.addingTimeInterval(TimeInterval(point.t_ms) / 1000.0)
    }

    /// Get absolute timestamp for a relative millisecond offset
    /// - Parameter relativeMs: Milliseconds from session start
    /// - Returns: Absolute Date
    func absoluteTime(fromRelativeMs relativeMs: Int64) -> Date {
        startDate.addingTimeInterval(TimeInterval(relativeMs) / 1000.0)
    }

    /// Convert a cumulative-RR-time offset (t_ms) to a wall-clock Date.
    /// Finds the closest RR point by t_ms and uses its wallClockMs for accuracy.
    /// Falls back to t_ms-based time when wall-clock timestamps aren't available.
    func wallClockTime(forTMs tMs: Int64) -> Date {
        guard hasWallClockTimestamps, !points.isEmpty else {
            return absoluteTime(fromRelativeMs: tMs)
        }
        let index = closestIndex(to: tMs) { $0.t_ms }
        return absoluteTimeWallClock(at: index) ?? absoluteTime(fromRelativeMs: tMs)
    }

    /// Binary search for the point whose `key` is closest to `target`.
    /// `points` must be non-empty and ordered by `key`.
    private func closestIndex(to target: Int64, key: (RRPoint) -> Int64) -> Int {
        var low = 0
        var high = points.count - 1
        while low < high {
            let mid = (low + high) / 2
            if key(points[mid]) < target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        // Check if the point before is closer
        guard low > 0,
              abs(key(points[low - 1]) - target) < abs(key(points[low]) - target)
        else { return low }
        return low - 1
    }

    /// Get relative milliseconds from an absolute Date
    /// - Parameter date: Absolute Date
    /// - Returns: Milliseconds since session start
    func relativeMs(from date: Date) -> Int64 {
        MillisecondOffset.between(date, and: startDate, fallback: 0)
    }

    /// Find the RR point index closest to a given absolute time using wall-clock timestamps
    /// This is useful for aligning streaming data with Apple Sleep boundaries
    /// Falls back to cumulative RR time unless EVERY point has a wall clock:
    /// the binary search needs one ordered key, and a series with wall clocks
    /// on only some points (internal + streamed merged) mixing the two is not.
    /// - Parameter date: The target absolute Date
    /// - Returns: Index of the closest RR point, or nil if series is empty
    func indexClosestToWallClock(_ date: Date) -> Int? {
        guard !points.isEmpty else { return nil }
        let targetMs = MillisecondOffset.between(date, and: startDate, fallback: 0)
        guard points.allSatisfy({ $0.wallClockMs != nil }) else { return closestIndex(to: targetMs) { $0.t_ms } }
        return closestIndex(to: targetMs) { $0.wallClockMs ?? $0.t_ms }
    }

    /// When the series' last beat ended by its recorded clock
    /// (`[RRPoint].lastBeatEnd(after:)`, not `BeatTimeline.endMs`); the start
    /// when it has no beats.
    var actualEndDate: Date {
        points.lastBeatEnd(after: startDate) ?? startDate
    }

    /// The real clock time of a `t_ms` position: `wallClockTime(forTMs:)`
    /// inside the recording; before its first beat or after its last, the
    /// time at that end plus the distance past it. Every screen and report
    /// that shows an analysis position (a window, the nadir, a chart point)
    /// as a time of night reads it here, so a streamed night with a dropout
    /// shows when the beats were received, not the running sum of their
    /// intervals, which falls behind at every dropout.
    func clockTime(forTMs tMs: Int64) -> Date {
        guard let first = points.first, let last = points.last else { return absoluteTime(fromRelativeMs: tMs) }
        let edgeMs = min(max(tMs, first.t_ms), last.t_ms)
        return wallClockTime(forTMs: edgeMs).addingTimeInterval(Double(tMs - edgeMs) / 1000.0)
    }

    /// First beat to last on the real clock (`clockTime(forTMs:)`), in ms:
    /// how long the recording ran, a dropout included. `durationMs` sums the
    /// beats received and leaves every dropout out. Zero without beats.
    var clockSpanMs: Int64 {
        guard let first = points.first, let last = points.last else { return 0 }
        let seconds = clockTime(forTMs: last.t_ms).timeIntervalSince(clockTime(forTMs: first.t_ms))
        return max(0, Int64((seconds * 1000).rounded()))
    }
}
