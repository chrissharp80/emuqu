// Shared test data: RR points, artifact flags and a whole-second now.

@testable import Emuqu
import MachO
import XCTest

/// Create realistic RR points with sine-wave variability (deterministic).
/// - Parameters:
///   - count: Number of RR points to generate.
///   - meanRR: Mean RR interval in milliseconds (default 800).
///   - startMs: Starting timestamp in milliseconds (default 0).
/// - Returns: Array of RRPoint with physiologically clamped intervals.
func createRealisticPoints(count: Int, meanRR: Int = 800, startMs: Int64 = 0) -> [RRPoint] {
    var points: [RRPoint] = []
    var tMs = startMs
    for i in 0 ..< count {
        let variation = Int(sin(Double(i) / 50.0) * 40)
        let rr = max(300, meanRR + variation)
        points.append(RRPoint(t_ms: tMs, rr_ms: rr))
        tMs += Int64(rr)
    }
    return points
}

/// Create uniform RR points (no variability).
/// - Parameters:
///   - count: Number of RR points to generate.
///   - rrMs: Fixed RR interval in milliseconds (default 800).
/// - Returns: Array of RRPoint with identical intervals.
func createUniformPoints(count: Int, rrMs: Int = 800) -> [RRPoint] {
    (0 ..< count).map { i in
        RRPoint(t_ms: Int64(i) * Int64(rrMs), rr_ms: rrMs)
    }
}

/// Build clean artifact flags for every point.
/// - Parameter count: Number of flags to generate.
/// - Returns: Array of clean ArtifactFlags.
/// Now, on a whole second. A workout fixture whose GPS fix times are
/// encoded (to a tenth of a second) and whose samples sit on whole seconds
/// starts here, so a fix lands on the sample it was taken with whatever the
/// clock's fraction when the test runs.
func wholeSecondNow() -> Date {
    Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
}

func cleanFlags(count: Int) -> [ArtifactFlags] {
    Array(repeating: ArtifactFlags.clean, count: count)
}
