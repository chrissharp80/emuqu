@testable import Emuqu
import XCTest

/// Section 17.2: simulated people, whose true VO2max is known, run through
/// the real engine.
///
/// The default suite runs a smoke subset on the same code paths. The
/// population tables (at least 40 people, 50 walks each, several worlds) run
/// only with `EMUQU_VO2_SIMULATION=full` in the test process; each gated test
/// returns at once otherwise (see `VO2SimulationGate`). Every gated test
/// prints its numbers with `VO2SimMetrics.report` so the dedicated CI step's
/// log holds the table.
final class VO2SimulationTests: XCTestCase {
    // MARK: Smoke subset, default suite

    func testSmokeWalksRunThroughTheRealEngine() async {
        let results = await VO2SimRunner.run(VO2SimScenarios.smoke)
        XCTAssertEqual(results.count, 2)
        for result in results {
            XCTAssertNil(result.problem, "person \(result.index) did not build")
            XCTAssertEqual(result.records.count, 6, "every walk is recorded with an outcome")
            XCTAssertFalse(result.records.contains { $0.outcome == .solverFailure }, "person \(result.index): \(result.records.map(\.outcome))")
            XCTAssertTrue(result.finalEstimate.isFinite)
            XCTAssertLessThan(abs(result.error), 15, "person \(result.index): estimate \(result.finalEstimate), truth \(result.finalTruth)")
            XCTAssertGreaterThanOrEqual(result.shownLogSD, VO2Display.floorWithoutLabTest)
        }
        let used = results.flatMap(\.records).filter(\.isUsed).count
        XCTAssertGreaterThan(used, 0, "hard hilly walks qualify")
    }

    func testSmokeRunAndRideRunThroughTheRealEngine() async {
        let scenario = VO2SimScenario.named("smoke-run-ride", seed: 0x5_0002) { scenario in
            scenario.people = 1
            scenario.workouts = 2
            scenario.minutes = 35 ... 40
            scenario.schedule = [.run, .ride]
            scenario.hardShare = 1
        }
        let results = await VO2SimRunner.run(scenario)
        let result = results.first
        XCTAssertNil(result?.problem)
        XCTAssertEqual(result?.records.map(\.activity), [.run, .ride])
        XCTAssertFalse(result?.records.contains(where: { $0.outcome == .solverFailure }) ?? true)
    }

    /// Section 17.4: reprocessing a workout from the same starting state gives
    /// an identical result.
    func testReprocessingAWorkoutFromTheSameStateIsIdentical() {
        var random = VO2SimRandom(seed: 0x17_0004)
        let truth = VO2SimTruth.draw(world: .a, random: &random)
        let plan = VO2SimWorkoutPlan(
            index: 0, id: "same", day: 0, activity: .walk, route: .hilly, isHard: true, hasStops: false, minutes: 35, seed: 99,
            vo2max: truth.startVO2max, economyShift: 0, steadyShare: nil, coasting: false, heartRateEdit: .none
        )
        let input = VO2SimWorkoutMaker(truth: truth, plan: plan, sensors: VO2SimSensors()).input()
        XCTAssertEqual(input, VO2SimWorkoutMaker(truth: truth, plan: plan, sensors: VO2SimSensors()).input(), "the generator is deterministic")
        let context = VO2Fixtures.context(weightKg: truth.weightKg, resting: truth.restingMeasured, maximum: truth.formulaMaximum)
        let belief = VO2Fixtures.belief(vo2max: truth.startVO2max, maxHeartRate: truth.formulaMaximum, resting: truth.restingMeasured)
        let first = VO2WorkoutUpdater(input: input, context: context, belief: belief, effortScale: 1).update()
        let second = VO2WorkoutUpdater(input: input, context: context, belief: belief, effortScale: 1).update()
        XCTAssertEqual(first, second)
    }

    // MARK: World A, B, C and D (gated)

    func testWorldAAbsoluteErrorWithTheAgeFormula() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(VO2SimScenarios.worldA)
        assertBuilt(results)
        let rmse = VO2SimMetrics.rmse(results)
        VO2SimMetrics.report("World A, no anchor, age formula: RMSE", rmse, limit: "6.2")
        XCTAssertLessThanOrEqual(rmse, 6.2)
    }

    func testWorldAAbsoluteErrorWithAKnownMaximum() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(VO2SimScenarios.worldAKnownMax)
        assertBuilt(results)
        let rmse = VO2SimMetrics.rmse(results)
        VO2SimMetrics.report("World A, maximum known within 4 bpm: RMSE", rmse, limit: "6.0")
        XCTAssertLessThanOrEqual(rmse, 6.0)
    }

    func testWorldAAbsoluteErrorWithARampTest() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(VO2SimScenarios.worldARamp)
        assertBuilt(results)
        let rmse = VO2SimMetrics.rmse(results)
        VO2SimMetrics.report("World A, ramp test: RMSE", rmse, limit: "4.5")
        XCTAssertLessThanOrEqual(rmse, 4.5)
    }

    func testWorldAAbsoluteErrorNinetyDaysAfterALabTest() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(VO2SimScenarios.worldALab)
        assertBuilt(results)
        let rmse = VO2SimMetrics.rmse(results)
        VO2SimMetrics.report("World A, lab test, 90 days later: RMSE", rmse, limit: "3.4")
        XCTAssertLessThanOrEqual(rmse, 3.4)
    }

    func testWorldBAbsoluteError() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [VO2SimScenarios.worldB, VO2SimScenarios.worldBKnownMax] {
            let results = await population(scenario)
            assertBuilt(results)
            let rmse = VO2SimMetrics.rmse(results)
            VO2SimMetrics.report("World B, \(scenario.name): RMSE", rmse, limit: "7.8")
            XCTAssertLessThanOrEqual(rmse, 7.8, scenario.name)
        }
    }

    func testWorldsCAndDAbsoluteAndAverageError() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [VO2SimScenarios.worldC, VO2SimScenarios.worldD] {
            let results = await population(scenario)
            assertBuilt(results)
            let rmse = VO2SimMetrics.rmse(results)
            VO2SimMetrics.report("World \(scenario.name): RMSE", rmse, limit: "7.8")
            VO2SimMetrics.report("World \(scenario.name): average error", VO2SimMetrics.meanError(results), limit: "none")
            XCTAssertLessThanOrEqual(rmse, 7.8, scenario.name)
        }
    }

    func testHillyMinusFlatInWorldsCAndD() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [VO2SimScenarios.worldC, VO2SimScenarios.worldD] {
            let results = await population(scenario)
            let hill = VO2SimMetrics.hillyMinusFlat(results)
            VO2SimMetrics.report("World \(scenario.name): hilly minus flat, average over \(hill.people)", hill.average, limit: "±1.5")
            XCTAssertGreaterThan(hill.people, 0)
            XCTAssertLessThanOrEqual(abs(hill.average), 1.5, scenario.name)
        }
    }

    func testNinetyDayChangeErrorInEveryWorld() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [VO2SimScenarios.worldA, VO2SimScenarios.worldB, VO2SimScenarios.worldC, VO2SimScenarios.worldD] {
            let results = await population(scenario)
            let error = VO2SimMetrics.changeRMSE(results)
            VO2SimMetrics.report("World \(scenario.name): error in a 90-day change", error, limit: "2.8")
            XCTAssertLessThanOrEqual(error, 2.8, scenario.name)
        }
    }

    func testCoverageInWorldC() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(VO2SimScenarios.worldC)
        let one = VO2SimMetrics.coverage(results, sigmas: 1)
        let two = VO2SimMetrics.coverage(results, sigmas: 2)
        VO2SimMetrics.report("World C: truth inside ±1σ", one * 100, limit: "63 percent or more")
        VO2SimMetrics.report("World C: truth inside ±2σ", two * 100, limit: "90 percent or more")
        XCTAssertGreaterThanOrEqual(one, 0.63)
        XCTAssertGreaterThanOrEqual(two, 0.90)
    }

    func testCoverageInWorldsAAndB() async {
        guard VO2SimulationGate.isFull else { return }
        let worldA = await population(VO2SimScenarios.worldA)
        let shown = VO2SimMetrics.coverage(worldA, sigmas: 1)
        VO2SimMetrics.report("World A: truth inside the displayed range", shown * 100, limit: "63 percent or more")
        XCTAssertGreaterThanOrEqual(shown, 0.63)
        for scenario in [VO2SimScenarios.worldA, VO2SimScenarios.worldB] {
            let results = await population(scenario)
            let two = VO2SimMetrics.coverage(results, sigmas: 2)
            VO2SimMetrics.report("World \(scenario.name): truth inside ±2σ", two * 100, limit: "90 percent or more")
            XCTAssertGreaterThanOrEqual(two, 0.90, scenario.name)
        }
    }

    func testHillyMinusFlatInWorldsAAndB() async {
        guard VO2SimulationGate.isFull else { return }
        let limits: [(VO2SimScenario, Double)] = [(VO2SimScenarios.worldA, 0.8), (VO2SimScenarios.worldB, 1.5)]
        for (scenario, limit) in limits {
            let results = await population(scenario)
            let hill = VO2SimMetrics.hillyMinusFlat(results)
            VO2SimMetrics.report("World \(scenario.name): hilly minus flat, average over \(hill.people)", hill.average, limit: "±\(limit)")
            VO2SimMetrics.report("World \(scenario.name): hilly minus flat, spread between people", hill.spread, limit: "2.8")
            XCTAssertGreaterThan(hill.people, 0)
            XCTAssertLessThanOrEqual(abs(hill.average), limit, scenario.name)
            XCTAssertLessThanOrEqual(hill.spread, 2.8, scenario.name)
        }
    }

    func testTrueMaximumTwentyAboveOrBelowTheAgeFormula() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [VO2SimScenarios.maxAboveFormula, VO2SimScenarios.maxBelowFormula] {
            let results = await population(scenario)
            assertBuilt(results)
            let rmse = VO2SimMetrics.rmse(results)
            let hill = VO2SimMetrics.hillyMinusFlat(results)
            VO2SimMetrics.report("\(scenario.name): RMSE", rmse, limit: "7.0")
            VO2SimMetrics.report("\(scenario.name): hill average", hill.average, limit: "±1.2")
            XCTAssertLessThanOrEqual(rmse, 7.0, scenario.name)
            XCTAssertLessThanOrEqual(abs(hill.average), 1.2, scenario.name)
        }
    }

    func testGradeReadingTenPercentHighOrLow() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [VO2SimScenarios.gradeHigh, VO2SimScenarios.gradeLow] {
            let results = await population(scenario)
            assertBuilt(results)
            let rmse = VO2SimMetrics.rmse(results)
            let hill = VO2SimMetrics.hillyMinusFlat(results)
            VO2SimMetrics.report("\(scenario.name): RMSE", rmse, limit: "5.8")
            VO2SimMetrics.report("\(scenario.name): hill average", hill.average, limit: "±0.8")
            XCTAssertLessThanOrEqual(rmse, 5.8, scenario.name)
            XCTAssertLessThanOrEqual(abs(hill.average), 0.8, scenario.name)
        }
    }

    func testStartingEstimateFarTooLowRecoversOverTwentyHardWalks() async {
        guard VO2SimulationGate.isFull else { return }
        let all = await population(VO2SimScenarios.wrongStart)
        let results = VO2SimMetrics.built(all)
        let afterFirst = VO2SimMetrics.mean(results.compactMap { $0.records.first?.estimate })
        let afterAll = VO2SimMetrics.mean(results.map(\.finalEstimate))
        VO2SimMetrics.report("Truth 45, start 25: average after the first walk", afterFirst, limit: "none")
        VO2SimMetrics.report("Truth 45, start 25: average after 20 walks", afterAll, limit: "36 or more")
        XCTAssertGreaterThanOrEqual(afterAll, 36)
    }

    func testSolverFailuresAreRare() async {
        guard VO2SimulationGate.isFull else { return }
        var failures = 0
        var solved = 0
        for scenario in VO2SimScenarios.mainWorlds {
            let results = await population(scenario)
            let count = VO2SimMetrics.solverFailureShare(results)
            failures += count.failures
            solved += count.solved
        }
        let share = Double(failures) / Double(max(solved, 1))
        VO2SimMetrics.report("Solver failures in \(solved) solved workouts, percent", share * 100, limit: "under 0.5")
        XCTAssertGreaterThan(solved, 0)
        XCTAssertLessThan(share, 0.005)
    }

    // MARK: Helpers

    /// A population, every person of which must have built with a finite
    /// estimate: a test over people who failed would measure nothing.
    func population(_ scenario: VO2SimScenario, file: StaticString = #filePath, line: UInt = #line) async -> [VO2SimPersonResult] {
        let results = await VO2SimCache.shared.results(scenario)
        assertBuilt(results, people: scenario.people, file: file, line: line)
        for result in results where !result.finalEstimate.isFinite {
            XCTFail("person \(result.index) has no finite estimate", file: file, line: line)
        }
        return results
    }

    /// A scenario of the default size.
    func assertBuilt(_ results: [VO2SimPersonResult], file: StaticString = #filePath, line: UInt = #line) {
        assertBuilt(results, people: VO2SimulationGate.people, file: file, line: line)
    }

    func assertBuilt(_ results: [VO2SimPersonResult], people: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(results.count, people, "every simulated person of the scenario", file: file, line: line)
        for result in results where result.problem != nil {
            XCTFail("person \(result.index) did not build: \(result.problem ?? "")", file: file, line: line)
        }
    }
}
