@testable import Emuqu
import XCTest

/// Section 17.2, behavior tests that need a population or many solves. All
/// gated; see `VO2SimulationGate`.
extension VO2SimulationTests {
    static let threePerWeek = 7.0 / 3
    static let steadyHalfYear = VO2SimScenario.named("steady-half-year", seed: 0x3_0001) { scenario in
        scenario.dailyDrift = 0
        scenario.daysBetween = VO2SimulationTests.threePerWeek
        scenario.workouts = 82
    }
    static let riseOfTwentyPercent = steadyHalfYear.variant("rise-20") { $0.fitnessChange = VO2SimRamp(logChange: log(1.2), days: 90) }
    static let fitnessUpEconomyWorse = steadyHalfYear.variant("fitness-up-economy-worse") { scenario in
        scenario.workouts = 60
        scenario.fitnessChange = VO2SimRamp(logChange: log(1.08), days: 90)
        scenario.economyChange = VO2SimRamp(logChange: log(1.08), days: 90)
    }
    static let biasBase = VO2SimScenario.named("bias-base", seed: 0x3_0002) { $0.workouts = 25 }
    static let biasHigh = biasBase.variant("plus-8") { scenario in
        scenario.editedWorkouts = 20 ..< 25
        scenario.edit = VO2SimHeartRateEdit(bias: 8)
    }
    static let terrainMixed = VO2SimScenario.named("terrain-mixed", seed: 0x3_0003) { $0.workouts = 30 }
    static let terrainFlat = terrainMixed.variant("flat") { $0.hillyShare = 0 }
    static let terrainIdentical = terrainMixed.variant("identical") { scenario in
        scenario.steadyShares = [0.6]
        scenario.hardShare = 0
        scenario.stopShare = 0
    }
    static let burstsBase = VO2SimScenario.named("bursts-base", seed: 0x3_0004) { $0.workouts = 30 }
    static let bursts = burstsBase.variant("bursts") { $0.falseHeartRateEvery = 3 }
    static let uphillBase = VO2SimScenario.named("uphill-base", seed: 0x3_0005) { scenario in
        scenario.people = 20
        scenario.workouts = 3
        scenario.hillyShare = 1
        scenario.hardShare = 1
    }
    static let uphillHigh = uphillBase.variant("uphill-plus-20") { scenario in
        scenario.editedWorkouts = 0 ..< 3
        scenario.edit = VO2SimHeartRateEdit(bias: 20, uphillOnly: true)
    }
    static let speedBase = VO2SimScenario.named("speed-base", seed: 0x3_0006) { scenario in
        scenario.people = 20
        scenario.workouts = 20
    }
    static let speedJumps = speedBase.variant("wobble-jumps") { $0.sensors.speedFault = .wobbleAndJumps }
    static let positionsOnly = speedBase.variant("positions-only") { $0.sensors.speedFault = .positionsOnly(wobbleMeters: 3) }
    static let doubledBase = VO2SimScenario.named("doubled-base", seed: 0x3_0007) { scenario in
        scenario.people = 20
        scenario.workouts = 1
        scenario.hillyShare = 1
        scenario.hardShare = 1
        scenario.minutes = 45 ... 60
    }
    static let doubled = doubledBase.variant("doubled-minute") { $0.sensors.speedFault = .doubledMinute }
    static let importedFull = VO2SimScenario.named("imported-full", seed: 0x3_0008) { scenario in
        scenario.people = 20
        scenario.workouts = 10
        scenario.sensors.profile = .imported
    }
    static let importedThin = importedFull.variant("thin") { $0.sensors.thinHeartRate = true }
    static let slowWander = VO2SimScenarios.worldA.variant("slow-altitude-wander") { $0.sensors.slowGradeError = 0.5 }
    static let tooHighStart = VO2SimScenario.named("too-high-start", seed: 0x3_0009) { scenario in
        scenario.people = 20
        scenario.workouts = 15
        scenario.fixedVO2max = 30
        scenario.startingEstimate = 55
        scenario.steadyShares = [0.45, 0.55]
        scenario.hardShare = 0
        scenario.stopShare = 0
    }

    // MARK: Trend

    func testNothingChangingForHalfAYearRarelyShowsAChange() async {
        guard VO2SimulationGate.isFull else { return }
        let all = await population(Self.steadyHalfYear)
        let results = VO2SimMetrics.built(all)
        let changing: Set<VO2TrendStatus> = [.improving, .declining]
        let at90 = results.filter { result in
            VO2SimMetrics.checkpoint(result, nearDay: 90)?.trend.first.map { changing.contains($0.status) } ?? false
        }.count
        let at180 = results.filter { result in
            VO2SimMetrics.checkpoint(result, nearDay: 182)?.trend.contains(where: { changing.contains($0.status) }) ?? false
        }.count
        let people = Double(max(results.count, 1))
        VO2SimMetrics.report("No change: improving or declining at day 90, percent", Double(at90) / people * 100, limit: "5 or less")
        VO2SimMetrics.report("No change: improving or declining at day 180, percent", Double(at180) / people * 100, limit: "5 or less")
        XCTAssertLessThanOrEqual(Double(at90) / people, 0.05)
        XCTAssertLessThanOrEqual(Double(at180) / people, 0.05)
    }

    func testTwentyPercentRiseShowsInTheTrend() async {
        guard VO2SimulationGate.isFull else { return }
        let all = await population(Self.riseOfTwentyPercent)
        let results = VO2SimMetrics.built(all)
        let at90 = VO2SimMetrics.mean(results.compactMap { VO2SimMetrics.shownChange($0, atDay: 91) })
        let at180 = VO2SimMetrics.mean(results.compactMap { VO2SimMetrics.shownChange($0, atDay: 182) })
        VO2SimMetrics.report("Rise of 20 percent: change from day 0 at day 90, percent", at90 * 100, limit: "8 or more")
        VO2SimMetrics.report("Rise of 20 percent: change from day 0 at day 180, percent", at180 * 100, limit: "13 or more")
        XCTAssertGreaterThanOrEqual(at90, 0.08)
        XCTAssertGreaterThanOrEqual(at180, 0.13)
    }

    func testFitnessUpWithEconomyWorseShowsNoChange() async {
        guard VO2SimulationGate.isFull else { return }
        let all = await population(Self.fitnessUpEconomyWorse)
        let results = VO2SimMetrics.built(all)
        let changes = results.compactMap { result -> Double? in
            guard let checkpoint = result.checkpoints.last, let first = checkpoint.state.snapshots.first else { return nil }
            return VO2TrendComparison(state: checkpoint.state, snapshot: first, miss: 1).change
        }
        let average = VO2SimMetrics.mean(changes)
        VO2SimMetrics.report("Fitness up 8, economy worse 8: average shown change", average, limit: "±1")
        XCTAssertLessThanOrEqual(abs(average), 1)
    }

    // MARK: Terrain

    func testFlatOrIdenticalWalksKeepTheRangeWiderThanMixedTerrain() async {
        guard VO2SimulationGate.isFull else { return }
        let mixed = await population(Self.terrainMixed)
        let flat = await population(Self.terrainFlat)
        let identical = await population(Self.terrainIdentical)
        let mixedSD = VO2SimMetrics.mean(VO2SimMetrics.built(mixed).map(\.stateLogSD))
        let flatSD = VO2SimMetrics.mean(VO2SimMetrics.built(flat).map(\.stateLogSD))
        let identicalSD = VO2SimMetrics.mean(VO2SimMetrics.built(identical).map(\.stateLogSD))
        VO2SimMetrics.report("SD of v, all flat / mixed", flatSD / mixedSD, limit: "above 1")
        VO2SimMetrics.report("SD of v, all identical / mixed", identicalSD / mixedSD, limit: "above 1")
        XCTAssertGreaterThan(flatSD, mixedSD)
        XCTAssertGreaterThan(identicalSD, mixedSD)
    }

    // MARK: Heart rate that does not fit

    func testHeartRateEightHighForFiveWorkoutsLowersTheNumberAtMostThree() async {
        guard VO2SimulationGate.isFull else { return }
        let clean = await population(Self.biasBase)
        let biased = await population(Self.biasHigh)
        let fall = -VO2SimMetrics.mean(VO2SimMetrics.shifts(clean, biased))
        VO2SimMetrics.report("Heart rate 8 high for five workouts: average fall", fall, limit: "3 or less")
        XCTAssertLessThanOrEqual(fall, 3)
    }

    func testFalseHeartRateBurstsDoNotShiftTheNumber() async {
        guard VO2SimulationGate.isFull else { return }
        let clean = await population(Self.burstsBase)
        let edited = await population(Self.bursts)
        let shift = VO2SimMetrics.mean(VO2SimMetrics.shifts(clean, edited))
        let burstWorkouts = VO2SimMetrics.built(edited).flatMap(\.records).filter { $0.index % 3 == 2 }
        let rejected = burstWorkouts.filter { $0.outcome == .doesNotMatch }.count
        VO2SimMetrics.report("Bursts of false heart rate: average shift", shift, limit: "±0.5")
        VO2SimMetrics.report("Bursts of false heart rate: workouts marked does not match", Double(rejected), limit: "more than 0")
        XCTAssertLessThanOrEqual(abs(shift), 0.5)
        XCTAssertGreaterThan(rejected, 0)
    }

    /// A report row: the design asks how many such workouts are rejected and
    /// how far the rest move the number, without a limit.
    func testHeartRateTwentyHighUphillIsReported() async {
        guard VO2SimulationGate.isFull else { return }
        let clean = await population(Self.uphillBase)
        let edited = await population(Self.uphillHigh)
        let records = VO2SimMetrics.built(edited).flatMap(\.records)
        let rejected = records.filter { $0.outcome == .doesNotMatch }.count
        let used = records.filter(\.isUsed).count
        let shift = VO2SimMetrics.mean(VO2SimMetrics.shifts(clean, edited))
        VO2SimMetrics.report("Uphill heart rate 20 high: rejected as does not match", Double(rejected), limit: "report")
        VO2SimMetrics.report("Uphill heart rate 20 high: used", Double(used), limit: "report")
        VO2SimMetrics.report("Uphill heart rate 20 high: average shift", shift, limit: "report")
        XCTAssertGreaterThan(rejected + used, 0)
    }

    func testThinImportedHeartRateDoesNotShiftTheNumber() async {
        guard VO2SimulationGate.isFull else { return }
        let full = await population(Self.importedFull)
        let thin = await population(Self.importedThin)
        let shift = VO2SimMetrics.mean(VO2SimMetrics.shifts(full, thin))
        VO2SimMetrics.report("One heart-rate sample per block: average shift", shift, limit: "±0.5")
        XCTAssertLessThanOrEqual(abs(shift), 0.5)
    }

    // MARK: Speed and grade faults

    func testChipSpeedWobbleAndJumpsBarelyShiftTheNumber() async {
        guard VO2SimulationGate.isFull else { return }
        let clean = await population(Self.speedBase)
        let faulty = await population(Self.speedJumps)
        let shift = VO2SimMetrics.mean(VO2SimMetrics.shifts(clean, faulty))
        VO2SimMetrics.report("Chip speed wobble and jumps: average shift", shift, limit: "under 1.5")
        XCTAssertLessThan(abs(shift), 1.5)
    }

    func testPositionOnlySpeedWithWobbleBarelyShiftsTheNumber() async {
        guard VO2SimulationGate.isFull else { return }
        let clean = await population(Self.speedBase)
        let faulty = await population(Self.positionsOnly)
        let shift = VO2SimMetrics.mean(VO2SimMetrics.shifts(clean, faulty))
        VO2SimMetrics.report("Position-only speed with 3 m wobble: average shift", shift, limit: "under 1.5")
        XCTAssertLessThan(abs(shift), 1.5)
    }

    func testOneMinuteOfDoubledChipSpeedBarelyMovesTheWorkout() async {
        guard VO2SimulationGate.isFull else { return }
        let clean = await population(Self.doubledBase)
        let faulty = await population(Self.doubled)
        let shifts = VO2SimMetrics.shifts(clean, faulty).map(abs)
        VO2SimMetrics.report("60 s of doubled chip speed: average absolute shift", VO2SimMetrics.mean(shifts), limit: "0.5")
        VO2SimMetrics.report("60 s of doubled chip speed: largest shift", shifts.max() ?? 0, limit: "0.5")
        XCTAssertLessThanOrEqual(shifts.max() ?? 0, 0.5)
    }

    func testSlowlyWanderingAltitudeErrorKeepsTheHillBiasSmall() async {
        guard VO2SimulationGate.isFull else { return }
        let results = await population(Self.slowWander)
        let hill = VO2SimMetrics.hillyMinusFlat(results)
        VO2SimMetrics.report("Altitude wandering 0.5 grade points: hilly minus flat", hill.average, limit: "±1.0")
        XCTAssertLessThanOrEqual(abs(hill.average), 1.0)
    }

    // MARK: Starting estimate too high

    func testStartingEstimateFarTooHighEscapesWithinTenWorkouts() async {
        guard VO2SimulationGate.isFull else { return }
        let all = await population(Self.tooHighStart)
        let results = VO2SimMetrics.built(all)
        XCTAssertFalse(results.isEmpty)
        for result in results {
            let firstUsed = result.records.firstIndex(where: \.isUsed)
            XCTAssertNotNil(firstUsed, "person \(result.index): \(result.records.map(\.outcome))")
            XCTAssertLessThan(firstUsed ?? .max, 10, "person \(result.index)")
            XCTAssertLessThan(result.finalEstimate, 55, "person \(result.index)")
        }
    }
}
