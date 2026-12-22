// Live-workout claims (heart rate, power, alpha1, HR drift) checked against the
// recorder's context or the broker's snapshot, each within its metric's tolerance.

import Foundation
import os

extension MetricsVerifier {
    // MARK: - Per-metric claim checks
    //
    // One function per metric. Each scans the model's text for a claimed value
    // and reports it only when it disagrees with the live value by more than
    // that metric's tolerance (`LiveTolerance`) — the tolerances differ
    // because the metrics do.
    //
    // Each takes the live value; when it is nil, verification is skipped for
    // that metric (the AI might be replying about a topic with no live
    // workout in flight).
    //
    // The live patterns require the "your <metric> is" / "<metric> right now"
    // shape. A bare "150 bpm" is usually a target or a different metric. The
    // unit is optional after that shape, because the prompt's own example is
    // "Your HR is 150"; a number followed by a range dash, a percent or a time
    // unit is not a reading.

    /// The live values one verification pass checks against. Both live
    /// sources (the recorder's `WorkoutAIContext` and the broker's
    /// `LiveWorkoutSnapshot`) reduce to this.
    private struct LiveValues {
        let heartRate: Int?
        /// False when a strap measured `heartRate`; true or nil (not
        /// recorded) when it may be the Apple Watch's, read from Apple Health.
        let heartRateFromWatch: Bool?
        let powerWatts: Int?
        let alpha1: Double?
        let hrDriftPercent: Double?
    }

    /// "your HR is 142 bpm" / "heart rate right now 142". The 5 bpm
    /// tolerance covers averaging windows + sample drift without letting a
    /// 30-bpm fabrication slide. The correction is marked `.appleHealth`
    /// unless a strap measured the heart rate.
    private static func heartRateDiscrepancies(in text: String, actual: Int?, fromWatch: Bool?) -> [Discrepancy] {
        guard let hr = actual else { return [] }
        let sensitivity: TurnSensitivity? = fromWatch == false ? nil : .appleHealth
        return claimsMatching(
            in: text,
            pattern: #"\b(?:your\s+(?:current\s+|live\s+)?(?:HR|heart\s+rate)(?:\s+is|['’]s)?|(?:HR|heart\s+rate)\s+(?:is\s+)?(?:right\s+now|currently|now))(?:\s+(?:is|now|currently|right\s+now|sitting|at|around|about))*"#
                + #"\s+(?<claim>(?<value>\d{2,3})(?:\s*(?:bpm|beats\s+per\s+minute))?)\b(?!\s*(?:%|[-–/]|\.\d)|\s*(?:percent|seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?)\b)"#,
            check: ClaimCheck(actual: Double(hr), tolerance: LiveTolerance.heartRateBPM, metric: "HR", sensitivity: sensitivity) { "\(Int($0.rounded())) bpm" }
        )
    }

    /// "your power is 265 W" / "power right now 265 watts".
    ///
    /// 15 W tolerance — running power is noisy.
    private static func powerDiscrepancies(in text: String, actual: Int?) -> [Discrepancy] {
        guard let watts = actual else { return [] }
        return claimsMatching(
            in: text,
            pattern: #"\b(?:your\s+(?:current\s+|live\s+)?(?:power|wattage)(?:\s+is|['’]s)?|(?:power|wattage)\s+(?:is\s+)?(?:right\s+now|currently|now))(?:\s+(?:is|now|currently|right\s+now|sitting|at|around|about))*"#
                + #"\s+(?<claim>(?<value>\d{2,4})(?:\s*(?:W|watts?))?)\b(?!\s*(?:%|[-–/]|\.\d)|\s*(?:percent|seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?)\b)"#,
            check: ClaimCheck(actual: Double(watts), tolerance: LiveTolerance.powerWatts, metric: "power_watts") { "\(Int($0.rounded())) W" }
        )
    }

    /// "your α1 is 0.72" / "your DFA alpha1 sitting at 0.65" / "α1 right
    /// now 1.05". A threshold ("α1 below 0.75") is not a claim about now.
    /// The 0.10 tolerance is the smallest physiologically meaningful
    /// difference.
    private static func alpha1Discrepancies(in text: String, actual: Double?) -> [Discrepancy] {
        guard let actual else { return [] }
        return claimsMatching(
            in: text,
            pattern: #"(?:\byour\s+(?:current\s+|live\s+)?(?:DFA\s*)?(?:α1|alpha\s*1)(?:\s+is|['’]s)?|(?:DFA\s*)?(?:α1|alpha\s*1)\s+(?:is\s+)?(?:right\s+now|currently|now))(?:\s+(?:is|now|currently|right\s+now|sitting|at|around|about))*\s+(?<claim>(?<value>\d+\.\d+))"#,
            check: ClaimCheck(actual: actual, tolerance: LiveTolerance.alpha1, metric: "alpha1") { String(format: "%.2f", $0) }
        )
    }

    /// "your HR drift is 8.5%" / "drift right now 6%".
    private static func hrDriftDiscrepancies(in text: String, actual: Double?) -> [Discrepancy] {
        guard let actual else { return [] }
        return claimsMatching(
            in: text,
            pattern: #"\b(?:your\s+(?:current\s+|live\s+)?(?:HR\s+|heart[-\s]rate\s+)?drift(?:\s+is|['’]s)?|(?:HR\s+|heart[-\s]rate\s+)?drift\s+(?:is\s+)?(?:right\s+now|currently|now))(?:\s+(?:is|now|currently|right\s+now|sitting|at|around|about))*\s+(?<claim>(?<value>\d+(?:\.\d+)?)\s*%)"#,
            check: ClaimCheck(actual: actual, tolerance: LiveTolerance.hrDriftPercent, metric: "hr_drift_percent") { String(format: "%.1f%%", $0) }
        )
    }

    /// Live-workout claims (HR, power, α1, drift) against a recorder
    /// context. The pipelines check against the broker instead
    /// (`verifyReply`); this form reads the same fields from the recorder's
    /// own context.
    static func verify(_ text: String, against snapshot: WorkoutAIContext?) -> [Discrepancy] {
        guard let snapshot else { return [] }
        return verifyLive(text, values: LiveValues(
            heartRate: snapshot.heartRate, heartRateFromWatch: nil, powerWatts: snapshot.powerWatts,
            alpha1: snapshot.alpha1, hrDriftPercent: snapshot.liveHRDriftPercent
        ))
    }

    /// Live-workout claims (HR, power, α1, drift) against the broker's
    /// snapshot: the values the model's live tools return, and the one live
    /// source both the chat and the voice pipelines check against
    /// (`verifyReply`), so a spoken number and a saved one cannot come from
    /// two readings.
    static func verify(_ text: String, againstLive live: AssistantContext.LiveWorkoutSnapshot?) -> [Discrepancy] {
        guard let live else { return [] }
        return verifyLive(text, values: LiveValues(
            heartRate: live.heartRate, heartRateFromWatch: live.heartRateFromWatch, powerWatts: live.powerWatts,
            alpha1: live.alpha1, hrDriftPercent: live.liveHRDriftPercent
        ))
    }

    /// Runs the live checks on the spelled-number-normalised text, so a
    /// voice reply's "one hundred sixty" is checked like "160", and maps
    /// each range back to `text`. Ranges index `text`, which is what the
    /// voice pipeline splices into.
    private static func verifyLive(_ text: String, values: LiveValues) -> [Discrepancy] {
        let normalized = SpelledNumberNormalizer.normalizeWithRewrites(text)
        let found = heartRateDiscrepancies(in: normalized.text, actual: values.heartRate, fromWatch: values.heartRateFromWatch)
            + powerDiscrepancies(in: normalized.text, actual: values.powerWatts)
            + alpha1Discrepancies(in: normalized.text, actual: values.alpha1)
            + hrDriftDiscrepancies(in: normalized.text, actual: values.hrDriftPercent)
        return found.compactMap { remap($0, from: normalized.text, to: text, rewrites: normalized.rewrites) }
    }

    /// How far a live-workout claim may be from the snapshot before it is
    /// corrected: the reading moves between the tool call the model answered
    /// from and this check. Stored values (training load, the night's RMSSD,
    /// the recovery score, sleep) have no such allowance: the model and this
    /// check read the same stored number, so a claim about one is held to
    /// the rounding it is written to (`claimRounding`).
    private enum LiveTolerance {
        static let heartRateBPM = 5.0 // averaging windows and drift, never a 30 bpm fabrication
        static let powerWatts = 15.0 // running power is noisy
        static let alpha1 = 0.10 // the smallest physiologically meaningful difference
        static let hrDriftPercent = 1.5
    }
}
