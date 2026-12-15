import Foundation

/// The night's average heart rate over the time spent asleep only.
///
/// The whole-recording average ("Avg HR") counts every clean beat from strap
/// on to strap off, so time lying awake, the wake-up and the minutes before
/// the strap comes off all pull it up. This one counts the same clean beats,
/// by the same per-beat rule, but only inside the night's asleep stages.
///
/// It is shown, never stored or scored: the recovery score and the sleep HR
/// baseline keep reading the analysis window's mean.
enum AsleepHeartRate {
    /// A stretch of the night on the beats' `t_ms` axis.
    typealias RangeMs = (startMs: Int64, endMs: Int64)

    /// Fewer clean asleep beats than this (about five minutes) shows no figure.
    static let minimumBeats = 300

    /// The mean of the artifact-clean beats inside `ranges`, each beat's
    /// heart rate taken as the whole-recording average takes it
    /// (`HRVAnalysisPipeline.plausibleHR`). A beat inside two overlapping
    /// ranges counts once. Nil below `minimumBeats`.
    static func meanOverRanges(points: [RRPoint], flags: [ArtifactFlags], ranges: [RangeMs]) -> Double? {
        guard !ranges.isEmpty else { return nil }
        var sum = 0.0
        var count = 0
        for (index, point) in points.enumerated() {
            if index < flags.count, flags[index].isArtifact { continue }
            guard ranges.contains(where: { point.t_ms >= $0.startMs && point.t_ms <= $0.endMs }),
                  let hr = HRVAnalysisPipeline.plausibleHR(of: point) else { continue }
            sum += hr
            count += 1
        }
        return count >= minimumBeats ? sum / Double(count) : nil
    }
}
