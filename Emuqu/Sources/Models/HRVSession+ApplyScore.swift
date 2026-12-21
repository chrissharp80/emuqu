import Foundation

extension HRVSession {
    /// The one write rule for a night's score.
    ///
    /// `.scored` stores the composite on the 0-10 scale, its breakdown and the
    /// frozen readiness. `.notScored` changes nothing and logs: a new night
    /// stays unscored and a stored night keeps the score it has.
    mutating func applyScore(_ outcome: RecoveryScoreCalculator.ScoreOutcome) {
        guard let breakdown = outcome.breakdown else {
            debugLog("[HRVSession] applyScore: scoring pass produced no finite composite for \(id); stored score left as it was", level: .error)
            return
        }
        recoveryScore = RecoveryScoreCalculator.toTenScale(breakdown.compositeScore)
        scoreBreakdown = breakdown
        frozenReadiness = ReanalysisService.computeFrozenReadiness(compositeScore: breakdown.compositeScore)
    }
}
