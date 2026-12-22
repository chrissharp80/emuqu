// Live time-in-zone for the active workout, from the per-second sample buffer.

import Foundation

/// Live time-in-zone breakdown for the active workout.
/// Walks the per-second sample buffer once and bins HR by percent of the
/// user's max HR (Z1 50–60 %, Z2 60–70 %, Z3 70–80 %, Z4 80–90 %,
/// Z5 90 %+). Time below 50 % of max is not binned. These are the same
/// bands the post-workout summary, the live zone colour and the assistant's
/// reference use, so live and finished time-in-zone agree.
///
/// Lets the AI answer "what zone has most of this run been in?"
/// mid-workout. Cheap (single linear pass over `samples` — typical
/// session is a few thousand entries).
///
/// Each sample stands for the seconds since the previous one, at most
/// `Alpha1ReportCards.maxSampleGapSec` (5), as in the finished workout's
/// zone time (`WorkoutPDFRenderer.hrZoneSeconds`), so a strap dropout or a
/// pause is not credited to the zone of the sample after it.
struct WorkoutZoneBreakdown: Equatable {
    let z1Sec: Int
    let z2Sec: Int
    let z3Sec: Int
    let z4Sec: Int
    let z5Sec: Int
    let totalSec: Int
    /// Most-time-in zone (1-5). Nil when all zones are zero.
    let dominantZone: Int?

    static let empty = WorkoutZoneBreakdown(
        z1Sec: 0, z2Sec: 0, z3Sec: 0, z4Sec: 0, z5Sec: 0,
        totalSec: 0, dominantZone: nil
    )

    static func compute(samples: [WorkoutSample], userMaxHR: Int) -> WorkoutZoneBreakdown {
        var fold = Fold(userMaxHR: userMaxHR)
        for s in samples { fold.add(s) }
        return fold.breakdown
    }

    /// `compute`, taking the samples one at a time in order, for one max HR.
    struct Fold {
        let userMaxHR: Int
        private var secs = [0, 0, 0, 0, 0]
        private var prevOffset = 0
        private var count = 0

        init(userMaxHR: Int) {
            self.userMaxHR = userMaxHR
        }

        mutating func add(_ s: WorkoutSample) {
            count += 1
            let dt = min(max(0, s.offsetSec - prevOffset), Alpha1ReportCards.maxSampleGapSec)
            prevOffset = s.offsetSec
            guard userMaxHR > 0, let hr = s.heartRate,
                  let zone = WorkoutZoneBreakdown.zoneIndex(fractionOfMax: Double(hr) / Double(userMaxHR))
            else { return }
            secs[zone] += dt
        }

        /// The breakdown of the samples added; empty without a max HR or a sample.
        var breakdown: WorkoutZoneBreakdown {
            guard userMaxHR > 0, count > 0 else { return .empty }
            let total = secs.reduce(0, +)
            return WorkoutZoneBreakdown(
                z1Sec: secs[0], z2Sec: secs[1], z3Sec: secs[2], z4Sec: secs[3], z5Sec: secs[4],
                totalSec: total,
                dominantZone: total > 0 ? (secs.enumerated().max(by: { $0.element < $1.element })?.offset).map { $0 + 1 } : nil
            )
        }
    }

    /// Zero-based zone for a heart rate as a fraction of max HR; nil below 50 %.
    private static func zoneIndex(fractionOfMax pct: Double) -> Int? {
        switch pct {
        case ..<0.50: nil
        case ..<0.60: 0
        case ..<0.70: 1
        case ..<0.80: 2
        case ..<0.90: 3
        default: 4
        }
    }
}
