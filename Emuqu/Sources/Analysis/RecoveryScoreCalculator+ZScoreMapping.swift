// Mapping the ln(RMSSD) z-score to a 0-100 score: the percentile mapping, the versioned
// band parameters and the interpolation between their anchors.

import CryptoKit
import Foundation

extension RecoveryScoreCalculator {
    /// Map z-score to 0–100 via the normal CDF (percentile of your own data).
    /// z = 0 → 50 (your average), z = +1 → 84 (84th percentile), z = −1 → 16
    /// This is the mathematically correct interpretation of a z-score:
    /// it tells you what fraction of your own readings you're above.
    /// NOTE: Not used for recovery scoring — see zToRecoveryScore.
    static func zToPercentileScore(_ z: Double) -> Double {
        guard !z.isNaN else {
            debugLog("[RecoveryScoreCalculator] zToPercentileScore: NaN z mapped to the neutral midpoint", level: .error)
            return ScoringBounds.neutralScore
        }
        let clamped = max(-3.0, min(3.0, z))
        return 0.5 * (1.0 + erf(clamped / sqrt(2.0))) * 100.0
    }

    /// Scoring parameters live in a versioned
    /// value type so (a) the bands aren't a magic literal buried inside a
    /// function, (b) tests / diagnostics can capture *which* parameter set
    /// produced a given score, and (c) future tuning passes can ship a `.v2`
    /// without rewriting the function — the only place the live params are
    /// referenced is `defaultScoringParameters`.
    struct ScoringParameters: Equatable {
        /// Stable identifier for the parameter snapshot. Bump when bands
        /// change. It is not stored on a score: a stored breakdown carries
        /// `ScoringVersion.current`, which names the band table it was scored
        /// with, so re-binding `defaultScoringParameters` bumps that too.
        let version: String
        /// Piecewise-linear breakpoints for `zToRecoveryScore`. Must be
        /// monotonically increasing in `z` and produce a valid 0–100 range
        /// at the endpoints (callers clamp anyway, but the contract is the
        /// expected shape).
        let zScoreBands: [(z: Double, score: Double)]

        static func == (lhs: ScoringParameters, rhs: ScoringParameters) -> Bool {
            lhs.version == rhs.version
                && lhs.zScoreBands.count == rhs.zScoreBands.count
                && zip(lhs.zScoreBands, rhs.zScoreBands).allSatisfy { $0.z == $1.z && $0.score == $1.score }
        }

        /// The invariant the doc comment above states, made checkable.
        ///
        /// "Must be monotonically increasing in `z`" needs enforcing,
        /// not just documenting: a non-monotonic table makes
        /// `zToRecoveryScore`'s interpolation factor negative or unbounded, and
        /// the function relies on its caller to clamp. Asserted by
        /// `ScoringCharacterizationTests.testShippedScoringParametersAreMonotonicAndInRange`
        /// for every parameter set the app can bind to. A test-side check by
        /// design: the band tables are compile-time constants, so the test
        /// run is where a bad table is caught, before it ships.
        var isMonotonicInZ: Bool {
            zip(zScoreBands, zScoreBands.dropFirst()).allSatisfy { $0.z < $1.z }
        }

        /// Endpoints must land inside the 0...100 range the rest of the model
        /// assumes, so a band table can never widen the score range by itself.
        var hasScoresInRange: Bool {
            zScoreBands.allSatisfy { $0.score >= ScoringBounds.minScore && $0.score <= ScoringBounds.maxScore }
        }
    }

    /// Calibrated so an average day (z≈0, decent sleep, balanced training)
    /// lands in the mid-70s. Genuinely good days reach the 80s, excellent
    /// days the high 80s / low 90s. Mapping z=0 to 80 would compress the
    /// upper range and put average-day composites at 80+.
    static let scoringParametersV1 = ScoringParameters(
        version: "v1.2026-05-01",
        zScoreBands: [
            (-3.0, 5.0),
            (-1.5, 25.0),
            (-0.5, 58.0),
            (0.0, 72.0),
            (0.5, 80.0),
            (1.5, 90.0)
        ]
    )

    /// SWC deadband. The v1 bands are piecewise-
    /// linear straight through z=0 with NO flat region, so within-noise
    /// variation (e.g. a z=-0.5 night that is *not* a real change per the
    /// Plews/Buchheit Smallest-Worthwhile-Change framework this calculator
    /// cites) drops the base score ~14 points (72 → 58) — a swing the
    /// physiology does not support. The SWC framework treats ln(RMSSD)
    /// within ±0.5 SD of the rolling mean as "stable / no change"; only
    /// deviations beyond ~0.75 SD are actionable. v2 therefore:
    ///   • flattens the band z ∈ [-0.5, +0.5] at the neutral 72 (no change),
    ///   • starts the meaningful drop below -0.75 SD (z=-0.75 → 64),
    ///   • keeps the steep below-baseline slope and the above-baseline
    ///     plateau (above baseline is ambiguous per the references).
    /// Endpoints (z=-3 → 5, z=1.5 → 90) are unchanged so the dynamic range
    /// and asymmetry the rest of the model assumes are preserved. Monotonic
    /// and clamped 0–100 by `zToRecoveryScore`.
    /// Smallest Worthwhile Change = 0.5·SD of rolling ln(RMSSD) — Plews et al.
    /// 2013; Buchheit, Front Physiol 2014;5:73.
    static let scoringParametersV2 = ScoringParameters(
        version: "v2.2026-06-22",
        zScoreBands: [
            (-3.0, 5.0),
            (-1.5, 25.0),
            (-0.75, 64.0),
            (-0.5, 72.0),
            (0.5, 72.0),
            (1.5, 90.0)
        ]
    )

    /// The parameter set the live app uses. Single-source-of-truth pointer
    /// — re-bind to `scoringParametersV2` (etc.) in the same release that
    /// rolls out a band tweak.
    static let defaultScoringParameters: ScoringParameters = scoringParametersV2

    /// Map z-score to 0–100 recovery score using SWC band model (Plews/Buchheit).
    ///
    /// Based on the Smallest Worthwhile Change framework: HRV at your personal
    /// baseline indicates good recovery, not mediocre. Above-baseline readings
    /// are ambiguous (parasympathetic rebound, possible overtraining) and plateau
    /// rather than continuing to climb. Below-baseline drops steeply because
    /// under-recovery is actionable.
    ///
    /// Default `parameters` is the live `defaultScoringParameters` (the v2
    /// bands). Tests and diagnostics can
    /// pass an alternate parameter set to verify a future re-tune.
    ///
    /// References:
    /// - Plews et al. (2013) SWC = ±0.5 SD of rolling ln(RMSSD) mean
    /// - Buchheit (2014) stability within SWC is the training goal
    /// - HRV4Training normal-range model (deviations outside range trigger concern)
    /// - Circulation (2001) non-monotonic HRV–parasympathetic relationship
    static func zToRecoveryScore(_ z: Double, parameters: ScoringParameters = defaultScoringParameters) -> Double {
        let bands = parameters.zScoreBands

        guard let lowest = bands.first, let highest = bands.last else { return ScoringBounds.neutralScore }
        // A non-finite z fails BOTH endpoint guards and every
        // `z <= hi.z` band test, so control would fall through to
        // `return highest.score`: NaN mapped to the MAXIMUM recovery score.
        // `FiniteHRVInputs` keeps NaN off the production path, but this function
        // is `internal static` and the failure direction was the wrong one.
        // "We do not know" degrades to the midpoint, never to "excellent".
        // NaN only: +/-infinity IS a well-ordered value ("infinitely above /
        // below baseline") and the endpoint guards below give it the honest
        // answer. NaN has no ordering, which is exactly why it fell through.
        guard !z.isNaN else {
            debugLog("[RecoveryScoreCalculator] zToRecoveryScore: NaN z mapped to the neutral midpoint", level: .error)
            return ScoringBounds.neutralScore
        }
        if z <= lowest.z { return lowest.score }
        if z >= highest.z { return highest.score }
        return interpolate(z, in: bands) ?? highest.score
    }

    /// Linear interpolation between the two bands that bracket `z`.
    /// Nil only when no band brackets it, which the endpoint guards above
    /// already exclude.
    private static func interpolate(_ z: Double, in bands: [(z: Double, score: Double)]) -> Double? {
        // The endpoint guards in the caller imply a non-empty band table,
        // but this must not trap if a future table is ever empty.
        for i in 0 ..< max(0, bands.count - 1) where z <= bands[i + 1].z {
            let lo = bands[i]
            let hi = bands[i + 1]
            let t = (z - lo.z) / (hi.z - lo.z)
            return lo.score + t * (hi.score - lo.score)
        }
        return nil
    }
}
