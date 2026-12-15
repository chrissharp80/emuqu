@testable import Emuqu
import XCTest

/// Section 17.2 behavior rows and section 17.4 checks that need several long
/// solves for one person at a time. Gated; see `VO2SimulationGate`.
extension VO2SimulationTests {
    /// SD of `v` after one used workout from the default start, or nil when
    /// the workout was not used.
    func singleWorkoutSD(person: Int, minutes: Double, activity: VO2SimActivityKind, sensors: VO2SimSensors) -> Double? {
        var random = VO2SimRandom(seed: VO2SimRandom.childSeed(0x4_0001, UInt64(person)))
        let truth = VO2SimTruth.draw(world: .a, random: &random)
        let plan = VO2SimWorkoutPlan(
            index: 0, id: "single-\(person)-\(Int(minutes))", day: 0, activity: activity, route: .hilly, isHard: true, hasStops: false,
            minutes: minutes, seed: random.next(), vo2max: truth.startVO2max, economyShift: 0, steadyShare: nil, coasting: false,
            heartRateEdit: .none
        )
        let input = VO2SimWorkoutMaker(truth: truth, plan: plan, sensors: sensors).input()
        let context = VO2Fixtures.context(weightKg: truth.weightKg, resting: truth.restingMeasured, maximum: truth.maxHeartRate)
        let belief = VO2Fixtures.belief(vo2max: truth.startVO2max, maxHeartRate: truth.maxHeartRate, resting: truth.restingMeasured)
        let result = VO2WorkoutUpdater(input: input, context: context, belief: belief, effortScale: 1).update()
        guard result.outcome == .used, let solution = result.solution else { return nil }
        return solution.covariance[0, 0].squareRoot()
    }

    /// The ratio of SD(v) after a workout twice as long to SD(v) after the
    /// shorter one, for each person whose two workouts were both used.
    func lengthRatios(short: Double, long: Double, activity: VO2SimActivityKind, sensors: VO2SimSensors) -> [Double] {
        (0 ..< 10).compactMap { person in
            guard let first = singleWorkoutSD(person: person, minutes: short, activity: activity, sensors: sensors),
                  let second = singleWorkoutSD(person: person, minutes: long, activity: activity, sensors: sensors) else { return nil }
            return second / first
        }
    }

    /// A steady error shared by the whole workout is one unknown, `u`, so a
    /// longer workout cannot average it away.
    func testGradeOnePointHighOverATwiceLongerWorkoutBarelyNarrowsTheRange() {
        guard VO2SimulationGate.isFull else { return }
        var sensors = VO2SimSensors()
        sensors.gradeOffset = 1
        let ratios = lengthRatios(short: 40, long: 80, activity: .walk, sensors: sensors)
        VO2SimMetrics.report("Grade 1 point high, twice as long: SD(v) ratio, average of \(ratios.count)", VO2SimMetrics.mean(ratios), limit: "0.9 or more")
        XCTAssertFalse(ratios.isEmpty)
        XCTAssertGreaterThanOrEqual(VO2SimMetrics.mean(ratios), 0.9)
    }

    func testPowerMeterSixPercentHighOverAThreeHourRideBarelyNarrowsTheRange() {
        guard VO2SimulationGate.isFull else { return }
        var sensors = VO2SimSensors()
        sensors.powerScale = 1.06
        let ratios = lengthRatios(short: 90, long: 180, activity: .ride, sensors: sensors)
        VO2SimMetrics.report("Power 6 percent high, 3 h against 90 min: SD(v) ratio, average of \(ratios.count)", VO2SimMetrics.mean(ratios), limit: "0.9 or more")
        XCTAssertFalse(ratios.isEmpty)
        XCTAssertGreaterThanOrEqual(VO2SimMetrics.mean(ratios), 0.9)
    }

    /// Sections 11, 15 and 17.4: replaying from any stored checkpoint gives
    /// the state, and every counter in it, that processing in order gave.
    func testReplayFromEveryStoredCheckpointMatchesContinuousProcessing() throws {
        guard VO2SimulationGate.isFull else { return }
        let scenario = VO2SimScenario.named("replay", seed: 0x4_0003) { scenario in
            scenario.people = 1
            scenario.workouts = 15
            scenario.hillyShare = 1
            scenario.hardShare = 0.6
        }
        let setup = VO2SimPersonRun(scenario: scenario, index: 0).history()
        guard case let .success(run) = setup.engine.build(until: setup.end) else { return XCTFail("The history did not build.") }
        XCTAssertGreaterThan(run.checkpoints.count, 2)
        XCTAssertTrue(run.records.contains { $0.outcome == .used }, "\(run.records.map(\.outcome))")
        for checkpoint in run.checkpoints {
            let stored = try JSONDecoder().decode(VO2Checkpoint.self, from: JSONEncoder().encode(checkpoint))
            let resumed = setup.engine.resume(from: stored, until: setup.end)
            XCTAssertEqual(resumed.state, run.state, "from \(checkpoint.weekStart)")
        }
    }
}
