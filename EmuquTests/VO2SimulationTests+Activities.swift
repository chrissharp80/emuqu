@testable import Emuqu
import XCTest

/// Section 17.2, other activities: the same generator with running, cycling
/// and mixed histories, the spread between people set by the starting SDs of
/// section 7.1. Every population here is gated; the hike with running
/// sections runs in the default suite.
extension VO2SimulationTests {
    static let running = VO2SimScenario.named("running-only", seed: 0x2_0001) { $0.schedule = [.run] }
    static let cycling = VO2SimScenario.named("cycling-only", seed: 0x2_0002) { $0.schedule = [.ride] }
    static let alternating = VO2SimScenario.named("walk-ride-alternating", seed: 0x2_0003) { $0.schedule = [.walk, .ride] }
    static let coasting = cycling.variant("coasting") { $0.coasting = true }
    static let walkingOnly = VO2SimScenario.named("walking-after-ramp-base", seed: 0x2_0004)
    static let rampThenWalking = walkingOnly.variant("ramp") { $0.anchor = .rampTest(day: -1) }

    func testRunningOnlyAndCyclingOnly() async {
        guard VO2SimulationGate.isFull else { return }
        for scenario in [Self.running, Self.cycling] {
            let results = await population(scenario)
            assertBuilt(results)
            let rmse = VO2SimMetrics.rmse(results)
            let two = VO2SimMetrics.coverage(results, sigmas: 2)
            VO2SimMetrics.report("\(scenario.name): RMSE", rmse, limit: "6.0")
            VO2SimMetrics.report("\(scenario.name): truth inside ±2σ", two * 100, limit: "90 percent or more")
            XCTAssertLessThanOrEqual(rmse, 6.0, scenario.name)
            XCTAssertGreaterThanOrEqual(two, 0.90, scenario.name)
        }
    }

    func testWalkingAndCyclingAlternatingHasNoSwingTiedToActivity() async {
        guard VO2SimulationGate.isFull else { return }
        let all = await population(Self.alternating)
        let results = VO2SimMetrics.built(all)
        let swings = results.compactMap { VO2SimMetrics.activitySwing($0, .ride, .walk) }
        let average = VO2SimMetrics.mean(swings)
        VO2SimMetrics.report("Walking and cycling alternating: ride minus walk, average over \(swings.count)", average, limit: "±1.5")
        XCTAssertGreaterThan(swings.count, 0)
        XCTAssertLessThanOrEqual(abs(average), 1.5)
    }

    func testRidesWithFrequentCoastingMeetTheRideLimit() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(Self.coasting)
        assertBuilt(results)
        let rmse = VO2SimMetrics.rmse(results)
        let two = VO2SimMetrics.coverage(results, sigmas: 2)
        VO2SimMetrics.report("Rides with frequent coasting: RMSE", rmse, limit: "6.0")
        XCTAssertLessThanOrEqual(rmse, 6.0)
        XCTAssertGreaterThanOrEqual(two, 0.90)
    }

    /// The on-foot range with a ramp test before the walks is compared with
    /// the same people and walks without it.
    func testRampTestThenOnlyWalkingNarrowsTheRangeAndKeepsTheTruthInside() async {
        guard VO2SimulationGate.isFull else { return }
        let without = await population(Self.walkingOnly)
        let withRamp = await population(Self.rampThenWalking)
        assertBuilt(withRamp)
        let two = VO2SimMetrics.coverage(withRamp, sigmas: 2)
        let narrower = VO2SimMetrics.mean(VO2SimMetrics.built(withRamp).map(\.stateLogSD))
        let wider = VO2SimMetrics.mean(VO2SimMetrics.built(without).map(\.stateLogSD))
        VO2SimMetrics.report("Ramp test then walking: truth inside ±2σ", two * 100, limit: "90 percent or more")
        VO2SimMetrics.report("Ramp test then walking: SD of v, with / without the ramp", narrower / wider, limit: "below 1")
        XCTAssertGreaterThanOrEqual(two, 0.90)
        XCTAssertLessThan(narrower, wider)
    }

    /// A hike with running sections: steps around each change of gait are
    /// doubtful, and their demand never spikes above what the running steps
    /// themselves cost, so the predicted heart rate does not jump there.
    func testHikeWithRunningSectionsHasNoPredictionJumpWhileDoubtful() {
        let seconds = 1800
        let running = (0 ..< seconds).map { $0 % 360 >= 240 }
        var input = VO2Fixtures.input(
            activity: .hike, speeds: running.map { $0 ? 2.8 : 1.3 }, grades: Array(repeating: 4, count: seconds),
            heartRates: Array(repeating: 140, count: seconds)
        )
        input.cadence = running.indices.map { VO2TimedValue(time: Double($0), value: running[$0] ? 165 : 115) }
        let steps = VO2StepBuilder(input: input).build()
        let model = VO2Fixtures.model(steps, surface: input.surface)
        let params = VO2Fixtures.parameters(VO2Fixtures.belief())
        let demands = model.demands(params)
        let rates = model.stepHeartRates(params)
        let doubtful = steps.indices.filter { steps[$0].isDoubtful || steps[$0].isFilled }
        let clean = steps.indices.filter { !steps[$0].isDoubtful && !steps[$0].isFilled && $0 > 0 }
        XCTAssertFalse(doubtful.isEmpty, "gait changes leave doubtful steps")
        let runningPeak = clean.filter { steps[$0].gait == .run }.map { demands[$0] }.max() ?? 0
        XCTAssertGreaterThan(runningPeak, 0)
        for index in doubtful {
            XCTAssertLessThanOrEqual(demands[index], runningPeak * 1.02, "step \(index)")
        }
        let cleanJump = clean.map { abs(rates[$0] - rates[$0 - 1]) }.max() ?? 0
        let doubtfulJump = doubtful.filter { $0 > 0 }.map { abs(rates[$0] - rates[$0 - 1]) }.max() ?? 0
        XCTAssertLessThanOrEqual(doubtfulJump, cleanJump + 0.5)
    }
}
