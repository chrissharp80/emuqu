// Training-load claims (TSB, ATL, CTL, ACWR) checked against the registry's
// live values.

import Foundation
import os

extension MetricsVerifier {
    /// Training load — ATL / CTL / TSB / ACWR.
    ///
    /// Source of truth is `TrainingLoadRegistry.live(from:)`,
    /// the same accessor the Dashboard, AI live block, and AI tools
    /// (`training.load.*`, `workout.live.today_readiness`) use. Reading
    /// `cache.sampleOn(today)` directly can lag
    /// `cache.current` by up to ~4 s during refresh — meaning the
    /// verifier would sometimes flag the AI's correct answer as a
    /// discrepancy. Routing through the registry makes verifier +
    /// model + dashboard share one truth.
    ///
    /// The model and this check read the same stored value, so a claim is
    /// held to the rounding it is written to ("-17" is ±0.5, "-17.2" ±0.05).
    ///
    /// The TSB pattern matches both an explicit minus and the spelled-out
    /// "negative N" the model sometimes emits: "TSB -17.2", "TSB negative
    /// 29", "TSB 7", and the phrasings the prompt itself uses: "TSB is -8.8",
    /// "TSB of", "TSB at", "TSB: ". Every pattern refuses a number that is a
    /// quantity of something else ("CTL 42-day window", "TSB 7 days").
    ///
    /// Skipped while training load is paused: the prompt leaves the load
    /// numbers out then, as the screens do, so there is no value to correct to.
    @MainActor
    static func trainingLoadDiscrepancies(in text: String, state: AppState) -> [Discrepancy] {
        guard !TrainingLoadVisibility.isPaused(state.settings),
              let load = TrainingLoadRegistry.live(from: state.trainingMetricsCache) else { return [] }
        return trainingLoadClaims(in: text, tsb: load.tsb, atl: load.atl, ctl: load.ctl, acwr: load.acwr)
    }

    /// TSB, ATL, CTL and ACWR claims in `text` that disagree with the given
    /// values.
    static func trainingLoadClaims(in text: String, tsb: Double, atl: Double, ctl: Double, acwr: Double?) -> [Discrepancy] {
        var found = claimsMatching(
            in: text,
            pattern: #"\bTSB(?:\s+(?:is|of|at|now|currently|today|sitting|sits|reads|stands\s+at|right\s+now))*(?:\s*[:=]\s*|\s+)"#
                + #"(?<claim>(?:(?:negative|minus)\s+)?(?<value>[-−]?\d+(?:\.\d+)?))(?!\d|\.\d|\s*%|\s*-?\s*(?:days?|d|hours?|hrs?|h|weeks?|wks?|nights?|mins?|minutes?|sessions?|workouts?)\b)"#,
            check: ClaimCheck(actual: tsb, metric: "TSB", negateOnSpelled: true, referent: .trainingLoad) { String(format: "%+.1f", $0) }
        )
        found += claimsMatching(
            in: text,
            pattern: #"\bATL(?:\s+(?:is|of|at|now|currently|today|sitting|sits|reads|stands\s+at|right\s+now))*(?:\s*[:=]\s*|\s+)(?<claim>(?<value>\d+(?:\.\d+)?))(?!\d|\.\d|\s*%|\s*-?\s*(?:days?|d|hours?|hrs?|h|weeks?|wks?|nights?|mins?|minutes?|sessions?|workouts?)\b)"#,
            check: ClaimCheck(actual: atl, metric: "ATL", referent: .trainingLoad) { String(format: "%.1f", $0) }
        )
        found += claimsMatching(
            in: text,
            pattern: #"\bCTL(?:\s+(?:is|of|at|now|currently|today|sitting|sits|reads|stands\s+at|right\s+now))*(?:\s*[:=]\s*|\s+)(?<claim>(?<value>\d+(?:\.\d+)?))(?!\d|\.\d|\s*%|\s*-?\s*(?:days?|d|hours?|hrs?|h|weeks?|wks?|nights?|mins?|minutes?|sessions?|workouts?)\b)"#,
            check: ClaimCheck(actual: ctl, metric: "CTL", referent: .trainingLoad) { String(format: "%.1f", $0) }
        )
        return found + acwrDiscrepancies(in: text, acwr: acwr)
    }

    /// ACWR, when the registry has one.
    private static func acwrDiscrepancies(in text: String, acwr: Double?) -> [Discrepancy] {
        guard let acwr else { return [] }
        return claimsMatching(
            in: text,
            pattern: #"\bACWR(?:\s+(?:is|of|at|now|currently|today|sitting|sits|reads|stands\s+at|right\s+now))*(?:\s*[:=]\s*|\s+)(?<claim>(?<value>\d+(?:\.\d+)?))(?!\d|\.\d|\s*%|\s*-?\s*(?:days?|d|hours?|hrs?|h|weeks?|wks?|nights?|mins?|minutes?|sessions?|workouts?)\b)"#,
            check: ClaimCheck(actual: acwr, metric: "ACWR", referent: .trainingLoad) { String(format: "%.2f", $0) }
        )
    }
}
