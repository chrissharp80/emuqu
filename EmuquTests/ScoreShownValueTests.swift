@testable import Emuqu
import XCTest

/// `ScoreVerdict.shownScore` / `shownValue`: a non-finite stored score has no
/// number to show (it is shown as "Score unavailable"), and a finite one is
/// clamped to 0…100.
final class ScoreShownValueTests: XCTestCase {
    func testNaNHasNoShownScore() {
        XCTAssertNil(ScoreVerdict.shownScore(.nan))
        XCTAssertNil(ScoreVerdict.shownValue(.nan))
    }

    func testInfinityHasNoShownScore() {
        XCTAssertNil(ScoreVerdict.shownScore(.infinity))
        XCTAssertNil(ScoreVerdict.shownValue(-.infinity))
    }

    func testAboveOneHundredIsClamped() {
        XCTAssertEqual(ScoreVerdict.shownScore(101), 100)
        XCTAssertEqual(ScoreVerdict.shownValue(101), 100)
    }

    func testBelowZeroIsClamped() {
        XCTAssertEqual(ScoreVerdict.shownScore(-3), 0)
    }

    func testShownValueKeepsTheUnroundedValue() {
        XCTAssertEqual(ScoreVerdict.shownValue(72.4), 72.4)
        XCTAssertEqual(ScoreVerdict.shownScore(72.4), 72)
    }

    /// The trap guard inside the verdict still takes any input.
    func testVerdictOfANonFiniteScoreDoesNotTrap() {
        XCTAssertEqual(ScoreVerdict(score: .nan), ScoreVerdict(score: 0))
    }
}
