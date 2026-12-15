@testable import Emuqu
import XCTest

/// Section 17.1: the arithmetic is right. Each expected value is the design's
/// printed number; two-decimal values are held to 0.005 and one-decimal
/// values to 0.05, half a unit in the last printed place.
final class VO2EquationTests: XCTestCase {
    let twoDecimals = 0.005
    let oneDecimal = 0.05

    func testLCDAMatchesTheTable() {
        let rows: [(grade: Double, expected: Double)] = [(0, 12.05), (10, 23.34), (20, 36.38), (-10, 8.46)]
        for row in rows {
            XCTAssertEqual(VO2CostModel.lcda(speed: 1.2, grade: row.grade), row.expected, accuracy: twoDecimals, "LCDA(1.2, \(row.grade))")
        }
    }

    func testMinimumMechanicsMatchesTheTable() {
        let rows: [(grade: Double, expected: Double)] = [(0, 10.16), (10, 20.64), (20, 31.12)]
        for row in rows {
            XCTAssertEqual(VO2CostModel.minimumMechanics(speed: 1.2, grade: row.grade), row.expected, accuracy: twoDecimals, "MM(1.2, \(row.grade))")
        }
    }

    func testWalkingBlendMatchesTheTable() {
        let rows: [(grade: Double, expected: Double)] = [(0, 11.06), (10, 21.95), (20, 33.65), (-10, 7.77)]
        for row in rows {
            XCTAssertEqual(VO2CostModel.walk(speed: 1.2, grade: row.grade), row.expected, accuracy: twoDecimals, "WALK(1.2, \(row.grade))")
        }
    }

    func testWalkingBlendIsContinuousThroughZeroGrade() {
        let below = VO2CostModel.walk(speed: 1.2, grade: -0.0001)
        let above = VO2CostModel.walk(speed: 1.2, grade: 0.0001)
        XCTAssertEqual(below, above, accuracy: 0.001)
    }

    func testRunningMatchesTheTable() {
        let rows: [(grade: Double, expected: Double)] = [(0, 36.69), (10, 60.66), (-10, 23.96)]
        for row in rows {
            XCTAssertEqual(VO2CostModel.run(speed: 3.0, grade: row.grade), row.expected, accuracy: twoDecimals, "RUN(3.0, \(row.grade))")
        }
    }

    func testWalkingDemandOnTrailInTheDefaultState() {
        let terms = VO2Fixtures.belief().mean.costTerms(gait: .walk)
        let demand = VO2DemandModel(surface: .trail, packKg: 0, bodyMassKg: 75).demand(.foot(speed: 1.2, grade: 10, gait: .walk), terms: terms)
        XCTAssertEqual(demand, 23.79, accuracy: twoDecimals)
    }

    /// VO2max 42, M 171, R 60, c 4, every other term at its default: the
    /// prediction in the last 15 s block of a 20-minute road climb.
    func testPredictedHeartRateInTheLastBlockOfATwentyMinuteClimb() {
        let steps = VO2Fixtures.climb(steps: 240, speed: 1.2, grade: 10)
        let model = VO2Fixtures.model(steps, resting: 60, maximum: 171)
        let params = VO2Fixtures.parameters(VO2Fixtures.belief(vo2max: 42, maxHeartRate: 171), drift: 4)
        let trace = VO2HeartRateTrace(values: model.stepHeartRates(params))
        let lastBlock = (1185 ..< 1200).map { trace.value(at: Double($0)) }
        XCTAssertEqual(lastBlock.reduce(0, +) / Double(lastBlock.count), 113.5, accuracy: oneDecimal)
    }

    func testHorizontalGPSSpeedIsConvertedAlongTheSlope() {
        let terms = VO2Fixtures.belief().mean.costTerms(gait: .walk)
        let along = VO2CostModel.alongSlope(horizontalSpeed: 1.2, grade: 10)
        let demand = VO2DemandModel(surface: .trail, packKg: 0, bodyMassKg: 75).demand(.foot(speed: along, grade: 10, gait: .walk), terms: terms)
        XCTAssertEqual(demand, 23.91, accuracy: twoDecimals)
    }

    /// The same row through the step builder: a recorded hike at 1.2 m/s of
    /// chip speed on a 10 percent barometer climb, tagged trail.
    func testHorizontalGPSSpeedThroughTheStepBuilder() throws {
        let seconds = 600
        var input = VO2Fixtures.input(
            activity: .hike, speeds: Array(repeating: 1.2, count: seconds), grades: Array(repeating: 10, count: seconds),
            heartRates: Array(repeating: 120, count: seconds)
        )
        input.surfaceTag = .trail
        let step = VO2StepBuilder(input: input).build()[60]
        guard case let .foot(speed, grade, gait) = step.workload else { return XCTFail("Expected a foot step, got \(step.workload)") }
        XCTAssertEqual(speed, 1.2 * (1.01).squareRoot(), accuracy: 1e-6)
        XCTAssertEqual(grade, 10, accuracy: 1e-6)
        XCTAssertEqual(gait, .walk)
        let terms = VO2Fixtures.belief().mean.costTerms(gait: .walk)
        let demand = VO2DemandModel(surface: input.surface, packKg: 0, bodyMassKg: 75).demand(step.workload, terms: terms)
        XCTAssertEqual(demand, 23.91, accuracy: twoDecimals)
    }

    func testBodyDataWaistEquation() throws {
        let body = VO2Body(age: 50, isFemale: false, weightKg: 80, restingHeartRate: 58)
        let answers = VO2SetupAnswers(waistCm: 85, exerciseFrequency: 3, exerciseIntensity: 5, exerciseDuration: 1.5, answeredAt: nil)
        XCTAssertEqual(answers.activityScore, 22.5)
        let estimate = try XCTUnwrap(VO2BodyData.waist(body, answers: answers))
        XCTAssertEqual(estimate.value, 50.2, accuracy: oneDecimal)
    }

    func testRampTestFriendValue() {
        XCTAssertEqual(VO2AnchorUpdate.friend(watts: 250, massKg: 75), 39.0, accuracy: oneDecimal)
    }

    /// Section 7.1: the starting SD of k_w from its two published parts.
    func testWalkingEconomyStartingSDMatchesTheDesign() {
        XCTAssertEqual(VO2StartingBelief.walkEconomySD, 0.148, accuracy: 0.0005)
        XCTAssertEqual(VO2StartingBelief.startingSD[.walkEconomy], VO2StartingBelief.walkEconomySD)
    }
}
