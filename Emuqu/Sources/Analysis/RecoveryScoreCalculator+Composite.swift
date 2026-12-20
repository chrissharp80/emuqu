import Foundation

// The scale helper for a composite score; the composite itself comes from
// `calculateWithBreakdown`, the vitals sub-score lives in `VitalsScoring`, and
// the number a person is shown comes from `ScoreVerdict.shownScore`.

extension RecoveryScoreCalculator {

    // MARK: - Display Helpers

    /// Convert a 0-100 composite to the 0-10 scale `session.recoveryScore` is
    /// STORED on. Screens multiply it back by 10 and display 0-100.
    static func toTenScale(_ score: Double) -> Double {
        score / 10.0
    }
}
