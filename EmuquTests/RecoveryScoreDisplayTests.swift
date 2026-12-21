@testable import Emuqu
import XCTest

/// Pins `ScoreVerdict.shownScore(_:)` — the single conversion from a raw
/// 0–100 score to the integer a person sees, or nil when there is none.
///
/// Every render site goes through it, so a session scoring 84.6 shows the
/// same number on Morning Results, its VoiceOver label, the Dashboard and the
/// exported filename. `Int(Double.nan)` traps in Swift; a non-finite score is
/// nil here and is shown as "Score unavailable", never as a number.
final class RecoveryScoreDisplayTests: XCTestCase {
    // MARK: - Rounding

    func testRoundsRatherThanTruncates() {
        XCTAssertEqual(ScoreVerdict.shownScore(84.6), 85, "84.6 must not render as 84")
        XCTAssertEqual(ScoreVerdict.shownScore(84.4), 84)
        XCTAssertEqual(ScoreVerdict.shownScore(84.5), 85, "half rounds away from zero")
    }

    /// The rounded score and the unrounded value agree for every finite raw
    /// score, including stored 0–10 scores scaled by 10.
    func testShownScoreIsTheRoundedShownValue() {
        for raw in Array(stride(from: -5.0, through: 105.0, by: 0.1)) + [-0.4, -0.6, 100.4, 100.6] {
            XCTAssertEqual(ScoreVerdict.shownScore(raw), ScoreVerdict.shownValue(raw).map { Int($0.rounded()) }, "\(raw)")
        }
        for score10 in stride(from: 0.0, through: 10.0, by: 0.01) {
            XCTAssertNotNil(ScoreVerdict.shownScore(score10 * 10), "\(score10)")
        }
    }

    // MARK: - Non-finite input has no number

    func testNonFiniteInputHasNoShownScore() {
        XCTAssertNil(ScoreVerdict.shownScore(.nan))
        XCTAssertNil(ScoreVerdict.shownScore(.signalingNaN))
        XCTAssertNil(ScoreVerdict.shownScore(.infinity))
        XCTAssertNil(ScoreVerdict.shownScore(-.infinity))
    }

    // MARK: - Clamping

    func testClampsToZeroThroughOneHundred() {
        XCTAssertEqual(ScoreVerdict.shownScore(-12.0), 0)
        XCTAssertEqual(ScoreVerdict.shownScore(140.0), 100)
        XCTAssertEqual(ScoreVerdict.shownScore(99.7), 100)
        XCTAssertEqual(ScoreVerdict.shownScore(0.0), 0)
        XCTAssertEqual(ScoreVerdict.shownScore(100.0), 100)
    }

    /// A shown score is a legal percentage — the score ring does
    /// `.trim(CGFloat(score) / 100)`, which misbehaves outside 0...1.
    func testShownScoreIsAlwaysALegalPercentage() {
        for raw in [-500.0, -0.4, 0.0, 50.0, 99.99, 100.0, 5_000.0] {
            let value = ScoreVerdict.shownScore(raw)
            XCTAssertNotNil(value)
            XCTAssertGreaterThanOrEqual(value ?? -1, 0)
            XCTAssertLessThanOrEqual(value ?? 101, 100)
        }
    }
}

// MARK: - VoiceOver names the score the ring shows

/// The ring is reused for the recovery score, the live readiness
/// (`ReadinessExplainView`, and `QuickResultsCard` when a reading has only an
/// ANS readiness) and the sleep score (`SleepDetailV2View`); each one is
/// announced by its own name, not as "Recovery score".
extension RecoveryScoreDisplayTests {
    @MainActor
    func testTheRingNamesTheScoreItShows() {
        pinEnglishLanguage()
        let bundle = LanguageManager.appBundle
        XCTAssertEqual(
            ScoreRing.scoreSentence(.recovery, score: 72, verdict: "Good", bundle: bundle),
            "Recovery score 72, Good, ring filled 72 percent."
        )
        XCTAssertEqual(
            ScoreRing.scoreSentence(.readiness, score: 72, verdict: "Good", bundle: bundle),
            "Readiness 72, Good, ring filled 72 percent."
        )
        XCTAssertEqual(
            ScoreRing.scoreSentence(.sleep, score: 72, verdict: "Good", bundle: bundle),
            "Sleep score 72, Good, ring filled 72 percent."
        )
    }
}
