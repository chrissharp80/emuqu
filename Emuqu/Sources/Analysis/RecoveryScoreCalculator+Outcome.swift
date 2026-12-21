import Foundation

extension RecoveryScoreCalculator {
    /// The parts of a scoring pass that came out finite when the composite
    /// did not. Nothing here is a score: it exists so a screen can still list
    /// the factors of a night it shows as unscored.
    struct NotScored {
        let tier: Int
        let factors: [ScoreFactor]
        let penalties: [String]
        let spo2PenaltyApplied: Bool
        /// The night's age and Comeback status the pass scored with, shown
        /// as on a scored night's breakdown.
        var scoredWith: NightScoringSettings?
    }

    /// What one scoring pass produced: a composite with its breakdown, or no
    /// composite because the weighted sum was not a finite number.
    ///
    /// Writers store a score only through `HRVSession.applyScore(_:)`, which
    /// changes nothing on `.notScored`, so a pass that cannot score never
    /// erases or replaces a score that is already stored.
    enum ScoreOutcome {
        case scored(ScoreBreakdown)
        case notScored(NotScored)

        /// The breakdown of a scored pass; nil when the pass did not score.
        var breakdown: ScoreBreakdown? {
            guard case let .scored(breakdown) = self else { return nil }
            return breakdown
        }

        /// The breakdown a screen shows for a night with no stored breakdown.
        ///
        /// An unscored pass keeps its factors and carries a NaN composite,
        /// which `ScoreVerdict.shownValue` turns into no shown score ("--").
        /// Only screens read this. It never reaches the archive: writers take
        /// a `ScoreOutcome`, and the archive's encoder rejects a NaN.
        var displayBreakdown: ScoreBreakdown {
            switch self {
            case let .scored(breakdown):
                return breakdown
            case let .notScored(parts):
                return ScoreBreakdown(
                    compositeScore: .nan, tier: parts.tier, factors: parts.factors,
                    penalties: parts.penalties, spo2PenaltyApplied: parts.spo2PenaltyApplied, scoredWith: parts.scoredWith
                )
            }
        }
    }
}
