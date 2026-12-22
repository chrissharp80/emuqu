// Overnight claims (RMSSD and the recovery score) checked against today's
// reliable overnight, with the recovery score read on the scale the claim uses.

import Foundation
import os

extension MetricsVerifier {
    /// Overnight HRV — RMSSD + recovery score. Source of truth: today's
    /// reliable overnight (`DeterministicIntent.todaysOvernightEntry`), the
    /// night whose recovery score the prompt gives as `recovery_score_today`.
    /// With no such night nothing is checked: an older night's numbers are
    /// not what the model was given. The recovery score comes from the
    /// archive index; the session file is decoded only when the text names
    /// RMSSD.
    @MainActor
    static func overnightDiscrepancies(in text: String, archive: SessionArchive, now: Date) -> [Discrepancy] {
        guard let entry = DeterministicIntent.todaysOvernightEntry(now: now, archive: archive) else { return [] }
        var found: [Discrepancy] = []
        if text.range(of: "rmssd", options: .caseInsensitive) != nil,
           let rmssd = archive.retrieveLightweightOrLog(entry.sessionId)?.analysisResult?.timeDomain.rmssd {
            found += rmssdClaims(in: text, rmssd: rmssd)
        }
        if let score10 = entry.recoveryScore {
            found += recoveryScoreClaims(in: text, score10: score10)
        }
        return found
    }

    /// "RMSSD 68 ms" / "RMSSD 76" / "RMSSD of 68" / "RMSSD is 48". A log
    /// RMSSD ("ln RMSSD 3.9") is another scale and is not checked.
    static func rmssdClaims(in text: String, rmssd: Double) -> [Discrepancy] {
        claimsMatching(
            in: text,
            pattern: #"(?<!\bln\s)(?<!\blog\s)\bRMSSD(?:\s+(?:is|of|at|now|currently|today|sitting|sits|reads|stands\s+at|right\s+now))*(?:\s*[:=]\s*|\s+)"#
                + #"(?<claim>(?<value>\d+(?:\.\d+)?)(?:\s*ms\b)?)(?!\d|\.\d|\s*%|\s*-?\s*(?:days?|d|hours?|hrs?|h|weeks?|wks?|nights?|mins?|minutes?|sessions?|workouts?)\b)"#,
            check: ClaimCheck(actual: rmssd, metric: "RMSSD", referent: .overnight) { String(format: "%.0f ms", $0) }
        )
    }

    /// "Recovery 9.1 of 10" / "Recovery 91" / "your recovery score is 72" /
    /// "recovery score of 72" / "recovery 85/100", the form the prompt's own
    /// live state uses — both the 0–10 and the 0–100 scale are
    /// reasonable, so a claim that matches the 0–10 form within tolerance is a
    /// different scale, not a lie, unless the claim names its scale ("/100",
    /// "out of 100"). "Recovery 48 hours" is a duration, not a
    /// score. A 0–100 correction is the integer the dashboard shows
    /// (`ScoreVerdict.shownScore`), not the raw score × 10. A non-finite
    /// stored score has no shown value, so no claim is checked against it.
    ///
    /// In a workout prescription "recovery" is the rest between reps: "a
    /// recovery of 200 m jog", "recovery of 90 s", "recovery at 130 bpm". A
    /// number with a distance, time, heart-rate, power or rep unit after it is
    /// that, not a score, and is left alone.
    static func recoveryScoreClaims(in text: String, score10: Double) -> [Discrepancy] {
        guard let shown = ScoreVerdict.shownScore(score10 * 10) else { return [] }
        return claimsMatching(
            in: text,
            pattern: notTheScoreBefore + #"\brecovery(?:\s+score)?(?:\s+(?:is|of|at|now|currently|today|sitting|sits|reads|stands\s+at|right\s+now))*(?:\s*[:=]\s*|\s+)(?<claim>(?<value>\d+(?:\.\d+)?))"#
                + #"\b(?!\.\d|\s*%|\s*-?\s*(?:days?|d|hours?|hrs?|h|weeks?|wks?|nights?|mins?|minutes?|sessions?|workouts?|m|meters?|metres?|km|kilometers?|kilometres?|k|mi|miles?|yd|yards?|ft|feet|s|secs?|seconds?|bpm|beats?|w|watts?|laps?|reps?|x|sets?|rounds?|strides?|steps?|times)\b)"#,
            check: ClaimCheck(
                actual: Double(shown), metric: "recovery_score",
                referent: .overnight
            ) { // assume 0-100 form first
                $0.rounded() == $0 ? String(format: "%.0f", $0) : String(format: "%.1f", $0)
            }
        ).compactMap { onTheClaimsScale($0, score10: score10, stated: statedScale(after: $0.range, in: text)) }
    }

    /// The scale written right after a claimed score: 10 for "/10", "of 10"
    /// or "out of 10", 100 for the same with 100, nil when none is written.
    private static func statedScale(after range: Range<String.Index>, in text: String) -> Int? {
        let tail = String(text[range.upperBound...].prefix(16))
        let whole = NSRange(location: 0, length: (tail as NSString).length)
        guard let match = DebugLogger.compiledPattern(#"^\s*(?:/|(?:out\s+)?of)\s*(10|100)\b"#, options: [.caseInsensitive])?
            .firstMatch(in: tail, range: whole) else { return nil }
        return Int((tail as NSString).substring(with: match.range(at: 1)))
    }

    /// "Heart rate recovery", "HR recovery", "HRR" and "cardiac recovery" are
    /// the beats per minute shed after effort, not the recovery score.
    private static let notTheScoreBefore = #"(?<!\brate\s)(?<!\bHRR?\s)(?<!\bcardiac\s)"#

    /// A claim that rounds to the score on the 0–10 scale is the same score, so it is
    /// dropped. A wrong claim of 10 or under is a 0–10 claim and is corrected
    /// on that scale: "Recovery 5 out of 10" must become "9.1 out of 10", not
    /// "91 out of 10". A number above 100 is on neither scale ("recovery at
    /// 140" is a heart rate), so it is not a score claim. A claim that writes
    /// its scale is read on that scale only: "8/100" is not 8 out of 10.
    private static func onTheClaimsScale(_ d: Discrepancy, score10: Double, stated: Int?) -> Discrepancy? {
        guard let claimed = Double(d.claimed) else { return d }
        guard claimed <= 100 else { return nil }
        guard stated != 10 || claimed <= 10 else { return nil }
        if stated == 100 { return d }
        let delta10 = abs(claimed - score10)
        guard delta10 > ReplyNumberGrounding.roundingHalfStep(of: d.claimed, before: "") + Self.roundingSlack else { return nil }
        guard claimed <= 10 else { return d }
        let actual10 = score10.rounded() == score10 ? String(format: "%.0f", score10) : String(format: "%.1f", score10)
        return Discrepancy(metric: d.metric, claimed: d.claimed, actual: actual10, absoluteDelta: delta10, range: d.range, sensitivity: d.sensitivity)
    }
}
