@testable import Emuqu
import Foundation
import XCTest

/// A workout's best 1-, 5- and 20-minute mean power.
@MainActor
final class MeanMaximalPowerTests: XCTestCase {
    private func steady(_ watts: Int, seconds: Int, from start: Int = 0) -> [WorkoutSample] {
        (0 ..< seconds).map { WorkoutSample(offsetSec: start + $0, powerWatts: watts) }
    }

    /// Twenty-five minutes at 150 W with a 90-second surge to 300 W: the
    /// 1-minute best is the surge, the longer bests are diluted by it less
    /// and less.
    func testEachDurationTakesItsOwnBestStretch() {
        let workout = steady(150, seconds: 600) + steady(300, seconds: 90, from: 600) + steady(150, seconds: 810, from: 690)
        let best = BestPowerEfforts(samples: workout)
        XCTAssertEqual(best.oneMinute, 300)
        XCTAssertEqual(best.fiveMinutes, 195) // 90 s at 300 W + 210 s at 150 W
        XCTAssertEqual(best.twentyMinutes, 161) // 90 s at 300 W + 1110 s at 150 W, rounded
    }

    func testAShortWorkoutFillsOnlyTheDurationsItLasted() {
        let best = BestPowerEfforts(samples: steady(200, seconds: 6 * 60))
        XCTAssertEqual(best.oneMinute, 200)
        XCTAssertEqual(best.fiveMinutes, 200)
        XCTAssertNil(best.twentyMinutes)
    }

    func testNoPowerGivesNoBests() {
        let best = BestPowerEfforts(samples: (0 ..< 600).map { WorkoutSample(offsetSec: $0) })
        XCTAssertTrue(best.isEmpty)
        XCTAssertNil(WorkoutStatsCards.bestPowerLine(best))
    }

    func testTheTwentyMinuteBestMatchesTheFTPEstimatorsEffort() {
        let workout = steady(180, seconds: 25 * 60)
        XCTAssertEqual(FTPAutoEstimator.bestTwentyMinuteMeanPower(workout), 180)
        XCTAssertEqual(BestPowerEfforts(samples: workout).twentyMinutes, 180)
    }
}
