@testable import Emuqu
import XCTest

/// `HRVSession.applyScore(_:)` is the one write rule for a night's score: a
/// scored pass stores it, and a pass that could not score changes nothing.
final class ScoreOutcomeWriteTests: XCTestCase {
    private static let stored = RecoveryScoreCalculator.ScoreBreakdown(
        compositeScore: 72, tier: 3, factors: [], penalties: [], spo2PenaltyApplied: false
    )
    private static let unscored = RecoveryScoreCalculator.ScoreOutcome.notScored(
        RecoveryScoreCalculator.NotScored(tier: 3, factors: [], penalties: [], spo2PenaltyApplied: false)
    )

    func testAnUnscoredPassLeavesAStoredScoreAsItWas() {
        var night = HRVSession(sessionType: .overnight)
        night.applyScore(.scored(Self.stored))
        let before = (night.recoveryScore, night.frozenReadiness, night.scoreBreakdown?.compositeScore)

        night.applyScore(Self.unscored)

        XCTAssertEqual(night.recoveryScore, before.0)
        XCTAssertEqual(night.frozenReadiness, before.1)
        XCTAssertEqual(night.scoreBreakdown?.compositeScore, before.2)
    }

    func testAnUnscoredPassLeavesANewNightUnscored() {
        var night = HRVSession(sessionType: .overnight)
        night.applyScore(Self.unscored)
        XCTAssertNil(night.recoveryScore)
        XCTAssertNil(night.scoreBreakdown)
        XCTAssertNil(night.frozenReadiness)
    }

    func testAScoredPassStoresTheTenPointScore() throws {
        var night = HRVSession(sessionType: .overnight)
        night.applyScore(.scored(Self.stored))
        XCTAssertEqual(try XCTUnwrap(night.recoveryScore), 7.2, accuracy: 1e-9)
        XCTAssertEqual(night.scoreBreakdown?.tier, 3)
        XCTAssertNotNil(night.frozenReadiness)
    }

    /// An unscored pass shows no score: its display copy carries no finite
    /// composite, so `ScoreVerdict.shownValue` gives nil ("--").
    func testAnUnscoredPassShowsNoScore() {
        XCTAssertNil(Self.unscored.breakdown)
        XCTAssertNil(ScoreVerdict.shownValue(Self.unscored.displayBreakdown.compositeScore))
    }

    /// The settings the pass scored with stay on the breakdown a screen
    /// shows for an unscored night, as on a scored one.
    func testAnUnscoredPassShowsTheSettingsItScoredWith() {
        let settings = RecoveryScoreCalculator.NightScoringSettings(isComebackModeActive: true, userAge: 52)
        let outcome = RecoveryScoreCalculator.ScoreOutcome.notScored(
            RecoveryScoreCalculator.NotScored(tier: 3, factors: [], penalties: [], spo2PenaltyApplied: false, scoredWith: settings)
        )
        XCTAssertEqual(outcome.displayBreakdown.scoredWith, settings)
    }
}
