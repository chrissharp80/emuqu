@testable import Emuqu
import XCTest

/// Today's workout share of steps, distance and flights is summed over the
/// workout windows Apple Health answered for. One window it did not answer
/// for leaves the share unknown, never 0, so the card does not show
/// "0 workout" for a day with workouts.
final class FitnessWorkoutAttributionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(steps: Int, meters: Double, flights: Int) -> HealthKitManager.DayActivityAnswer {
        .answered(HealthKitManager.DailyActivity(date: start, stepCount: steps, distanceMeters: meters, flightsClimbed: flights))
    }

    func testAnUnansweredWindowLeavesTheWorkoutShareUnknown() {
        XCTAssertNil(WorkoutAttribution.total(of: [window(steps: 100, meters: 80, flights: 1), .unanswered(start)]))
    }

    func testNoWorkoutWindowsIsAZeroShare() {
        XCTAssertEqual(WorkoutAttribution.total(of: []), .zero)
    }

    func testAnsweredWindowsAreSummed() {
        let total = WorkoutAttribution.total(of: [
            window(steps: 100, meters: 80, flights: 1),
            window(steps: 250, meters: 200, flights: 2)
        ])
        XCTAssertEqual(total, WorkoutAttribution(steps: 350, distanceMeters: 280, flights: 3))
    }

    func testACachedSnapshotWithoutAShareReadsAsUnknown() {
        let snapshot = UIStateCache.FitnessSnapshot(
            todayElevationMeters: 0, weekElevationMeters: 0,
            todayAttributedSteps: nil, todayAttributedDistanceMeters: 80, todayAttributedFlights: 1, day: start
        )
        XCTAssertNil(snapshot.todayAttribution)
    }

    func testASnapshotWrittenBeforeTheShareCouldBeUnknownStillDecodes() throws {
        let json = #"{"todayElevationMeters":0,"weekElevationMeters":0,"todayAttributedSteps":10,"todayAttributedDistanceMeters":5,"todayAttributedFlights":1}"#
        let snapshot = try JSONDecoder().decode(UIStateCache.FitnessSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.todayAttribution, WorkoutAttribution(steps: 10, distanceMeters: 5, flights: 1))
    }
}
