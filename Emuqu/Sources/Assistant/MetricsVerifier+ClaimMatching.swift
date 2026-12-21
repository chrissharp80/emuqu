// Turning a pattern match into a Discrepancy: the claimed value, the tolerance
// or rounding it is held to, and the referent it is a reading of.

import Foundation
import os

extension MetricsVerifier {
    /// What one claim is checked against: the true value, how far off a claim
    /// may be before it counts, and how to render both for the user.
    struct ClaimCheck {
        let actual: Double
        /// How far off a live claim may be (`LiveTolerance`); nil holds a
        /// claim about a stored value to the rounding it is written to
        /// (`claimRounding`).
        var tolerance: Double?
        let metric: String
        /// True when the regex can match a spelled-out "negative N" or
        /// "minus N" form, in which case the captured magnitude has to be
        /// negated by hand.
        var negateOnSpelled = false
        /// What the value is a reading of, which decides the words that put
        /// a claim on something else.
        var referent: ClaimReferent = .live
        /// `.appleHealth` when the value was read from Apple Health
        /// (`Discrepancy.sensitivity`).
        var sensitivity: TurnSensitivity?
        let formatter: (Double) -> String
    }

    /// What a checked value is a reading of.
    enum ClaimReferent {
        /// The live workout: HR, power, α1, drift.
        case live
        /// Today's training load: TSB, ATL, CTL, ACWR.
        case trainingLoad
        /// The night measured overnight: RMSSD, recovery, sleep. "Last night"
        /// is the current value for these rather than another time.
        case overnight
    }

    /// Room for binary rounding when a claim sits exactly half a unit off.
    static let roundingSlack = 1e-9

    /// Half a unit in the last place a claim's value is written to ("-17" is
    /// ±0.5, "-17.2" ±0.05), or the step an approximate claim rounds to
    /// ("about 90%"), as the reply grounding reads it.
    private static func claimRounding(_ match: NSTextCheckingResult, ns: NSString) -> Double {
        let valueRange = match.range(withName: "value")
        guard valueRange.location != NSNotFound else { return 0 } // no value written: `claimedValue` already refused the match
        return ReplyNumberGrounding.roundingHalfStep(of: ns.substring(with: valueRange), before: ns.substring(to: valueRange.location))
    }

    /// Generic claim matcher. Pulls the `value` group, parses it, applies
    /// the negate-on-spelled rule when the claim reads "negative N", skips
    /// claims whose sentence is about another time or a target, then
    /// compares against the actual value with the check's tolerance. The
    /// pattern runs on the text with markdown markup masked
    /// (`maskedForMatching`), so a bold label or a table cell is matched as
    /// plain text; everything else reads the text as written.
    static func claimsMatching(in text: String, pattern: String, check: ClaimCheck) -> [Discrepancy] {
        guard let regex = DebugLogger.compiledPattern(pattern, options: [.caseInsensitive]) else {
            return []
        }
        let ns = text as NSString
        let all = regex.matches(in: maskedForMatching(text), range: NSRange(location: 0, length: ns.length))
        return all.compactMap { discrepancy(from: $0, in: text, ns: ns, check: check) }
    }

    /// One regex match as a Discrepancy, or nil when it doesn't parse, lands
    /// inside tolerance, or is not a claim about the current value.
    private static func discrepancy(
        from match: NSTextCheckingResult,
        in text: String,
        ns: NSString,
        check: ClaimCheck
    ) -> Discrepancy? {
        let claimRange = match.range(withName: "claim")
        guard let claimed = claimedValue(match, ns: ns, check: check),
              isAboutTheCurrentValue(match.range, in: ns, referent: check.referent),
              !isRangeOrDelta(after: claimRange, in: ns) else { return nil }
        let delta = abs(claimed - check.actual)
        let allowed = check.tolerance ?? claimRounding(match, ns: ns) + roundingSlack
        guard delta > allowed, let r = Range(claimRange, in: text) else { return nil }
        return Discrepancy(
            metric: check.metric, claimed: check.formatter(claimed),
            actual: check.formatter(check.actual), absoluteDelta: delta, range: r, sensitivity: check.sensitivity
        )
    }

    /// The number a match claims: the `value` group, with a typographic minus
    /// read as a minus and a spelled "negative" or "minus" applied. Nil when a
    /// group is missing or does not parse.
    private static func claimedValue(_ match: NSTextCheckingResult, ns: NSString, check: ClaimCheck) -> Double? {
        let valueRange = match.range(withName: "value")
        let claimRange = match.range(withName: "claim")
        guard valueRange.location != NSNotFound, claimRange.location != NSNotFound,
              let value = Double(ns.substring(with: valueRange).replacingOccurrences(of: "\u{2212}", with: "-")) else { return nil }
        let spelledSign = ns.substring(with: claimRange).range(
            of: #"\b(?:negative|minus)\b"#, options: [.regularExpression, .caseInsensitive]
        ) != nil
        return check.negateOnSpelled && spelledSign ? -abs(value) : value
    }
}
