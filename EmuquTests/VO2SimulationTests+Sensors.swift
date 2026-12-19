@testable import Emuqu
import XCTest

/// Section 17.2 behavior rows about pauses, stops, grade and speed, checked
/// on hand-built recordings through the step builder and section 8's block
/// rules. No solve is needed, so these run in the default suite.
extension VO2SimulationTests {
    func steadyWalk(seconds: Int, speed: Double = 1.3, grade: Double = 8, heartRate: Double = 140) -> VO2WorkoutInput {
        VO2Fixtures.input(
            speeds: Array(repeating: speed, count: seconds), grades: Array(repeating: grade, count: seconds),
            heartRates: Array(repeating: heartRate, count: seconds)
        )
    }

    func testTenMinutePauseMidClimbLetsThePredictionFallAndRiseAgain() {
        let seconds = 2400
        let pause = 900 ..< 1500
        let speeds = (0 ..< seconds).map { pause.contains($0) ? 0 : 1.2 }
        var input = VO2Fixtures.input(speeds: speeds, grades: Array(repeating: 10, count: seconds), heartRates: Array(repeating: 130, count: seconds))
        input.pauses = [VO2Pause(start: 900, end: 1500)]
        let fixture = VO2Fixtures.selection(input)
        let demands = fixture.model.demands(fixture.prior)
        let rates = fixture.model.stepHeartRates(fixture.prior)
        XCTAssertTrue((181 ..< 299).allSatisfy { demands[$0] == VO2Units.standingCost }, "a pause is standing still")
        XCTAssertLessThan(rates[299], rates[179] - 10, "heart rate falls during the pause")
        XCTAssertGreaterThan(rates[359], rates[299] + 10, "and climbs again after it")
    }

    func testFortySecondStopMidClimbStillLetsLaterBlocksCompare() {
        let seconds = 1800
        let speeds = (0 ..< seconds).map { (1200 ..< 1240).contains($0) ? 0 : 1.2 }
        let input = VO2Fixtures.input(speeds: speeds, grades: Array(repeating: 10, count: seconds), heartRates: Array(repeating: 140, count: seconds))
        let fixture = VO2Fixtures.selection(input)
        XCTAssertTrue(fixture.comparedBlockStarts.contains { $0 < 1200 })
        XCTAssertTrue(fixture.comparedBlockStarts.contains { $0 >= 1240 && $0 < 1500 }, "\(fixture.comparedBlockStarts)")
    }

    /// Section 8, condition 3, on the learned lag: the doubt from a steep
    /// descent fades with τ = 180 s, not with the 90 s minimum.
    func testDescentThenClimbWaitsForTheFlagOnTheLearnedLag() {
        let seconds = 2400
        let grades = (0 ..< seconds).map { second -> Double in
            if second < 600 { return 0 }
            return second < 900 ? -8 : 10
        }
        let input = VO2Fixtures.input(speeds: Array(repeating: 1.2, count: seconds), grades: grades, heartRates: Array(repeating: 140, count: seconds))
        var slow = VO2Fixtures.belief(vo2max: 35)
        slow.mean[.logLag] = log(180)
        let slowFixture = VO2Fixtures.selection(input, belief: slow)
        let quickFixture = VO2Fixtures.selection(input, belief: VO2Fixtures.belief(vo2max: 35))
        let slowFirst = slowFixture.comparedBlockStarts.filter { $0 >= 900 }.min() ?? .infinity
        let quickFirst = quickFixture.comparedBlockStarts.filter { $0 >= 900 }.min() ?? .infinity
        XCTAssertGreaterThanOrEqual(slowFirst, 900 + 330, "180·ln(8) s after the descent at the earliest")
        XCTAssertLessThan(quickFirst, 900 + 330)
        XCTAssertTrue(slowFirst.isFinite, "the climb is compared once the flag has cleared")
        let waiting = Array(72 ..< 82)
        XCTAssertTrue(waiting.allSatisfy { slowFixture.selection.reasons[$0] == .doubtfulDemand }, "\(waiting.map { slowFixture.selection.reasons[$0] })")
    }

    /// Grade good on the flat; on the climbs, altitude so noisy that the grade
    /// stays uncertain at every window width: no block from the climbs is
    /// compared.
    func testGradeUncertainAtEveryWidthKeepsEveryClimbBlockOut() {
        let fixture = Self.noisyClimbs(altitudeSD: 50, seed: 0x6_0001)
        let uncertain = fixture.steps.indices.filter { Self.climbing($0 * 5) && fixture.steps[$0].gradeSD > 1.5 }
        XCTAssertGreaterThan(uncertain.count, 100, "the climbs stay uncertain at the widest window")
        XCTAssertFalse(fixture.selection.comparisons.isEmpty, "flat blocks still compare")
        for comparison in fixture.selection.comparisons {
            let touched = (comparison.firstStep * 5 ..< (comparison.lastStep + 1) * 5).contains { Self.climbing($0) }
            XCTAssertFalse(touched, "block \(comparison.block) is on a climb")
        }
    }

    /// About 3 points uncertain over 50 m on the climbs: the window widens and
    /// most of each climb's middle reads a certain grade near the true 12.
    func testModeratelyNoisyClimbsReadACertainGradeOverAWiderWindow() {
        let fixture = Self.noisyClimbs(altitudeSD: 3, seed: 0x6_0001)
        let middles = fixture.steps.indices.filter { index in
            let second = index * 5
            return Self.climbing(second) && second % 900 >= 660 && second % 900 < 840
        }
        let certain = middles.filter { fixture.steps[$0].gradeSD <= 1.5 }
        XCTAssertGreaterThan(certain.count * 2, middles.count, "most of each climb's middle is certain: \(certain.count) of \(middles.count)")
        let misses = certain.map { abs(fixture.steps[$0].grade - 12) }.sorted()
        guard !misses.isEmpty else { return XCTFail("no certain grade in the climbs' middles") }
        XCTAssertLessThanOrEqual(misses[misses.count / 2], 1.5, "the certain grades sit near the true 12")
    }

    private static func climbing(_ second: Int) -> Bool { second % 900 >= 600 }

    /// 2,700 s at 140 bpm: 600 s flat at 1.4 m/s, then 300 s at 12 percent and
    /// 1.1 m/s, three times, with normal noise of `altitudeSD` m on each
    /// climbing second's altitude.
    private static func noisyClimbs(altitudeSD: Double, seed: UInt64) -> VO2FixtureSelection {
        let seconds = 2700
        let climbs = (0 ..< seconds).map(climbing)
        var input = VO2Fixtures.input(
            speeds: climbs.map { $0 ? 1.1 : 1.4 }, grades: climbs.map { $0 ? 12 : 0 }, heartRates: Array(repeating: 140, count: seconds)
        )
        var random = VO2SimRandom(seed: seed)
        input.altitudes = input.altitudes.map { sample in
            var noisy = sample
            if climbs[min(Int(sample.time), seconds - 1)] { noisy.meters += random.normal(mean: 0, sd: altitudeSD) }
            return noisy
        }
        return VO2Fixtures.selection(input, belief: VO2Fixtures.belief(vo2max: 30))
    }

    func testShortSteepClimbsOnAFlatWalkAreComparedLikeAnyOther() {
        let seconds = 2160
        let climbing = (0 ..< seconds).map { $0 % 360 >= 270 }
        let input = VO2Fixtures.input(
            speeds: climbing.map { $0 ? 1.0 : 1.4 }, grades: climbing.map { $0 ? 15 : 0 }, heartRates: Array(repeating: 140, count: seconds),
            cadence: 115
        )
        let fixture = VO2Fixtures.selection(input, belief: VO2Fixtures.belief(vo2max: 30))
        XCTAssertTrue(fixture.steps.allSatisfy { $0.gait == .walk })
        XCTAssertTrue(fixture.selection.comparisons.contains { $0.meanGrade > 10 }, "climb blocks are compared")
    }

    func testChipSpeedOfMinusOneIsMissingNeverStanding() {
        for invalid in [VO2Fix(time: 0, latitude: 0, longitude: 0, horizontalAccuracy: 5, chipSpeed: -1, speedAccuracy: 0.3),
                        VO2Fix(time: 0, latitude: 0, longitude: 0, horizontalAccuracy: 5, chipSpeed: 1.2, speedAccuracy: -1)] {
            var input = steadyWalk(seconds: 1200, speed: 1.2)
            for index in input.fixes.indices where (600 ..< 630).contains(Int(input.fixes[index].time)) {
                input.fixes[index].chipSpeed = invalid.chipSpeed
                input.fixes[index].speedAccuracy = invalid.speedAccuracy
            }
            let steps = VO2StepBuilder(input: input).build()
            for index in 120 ..< 126 {
                XCTAssertFalse(steps[index].isStanding, "step \(index)")
                XCTAssertNotEqual(steps[index].workload, .standing, "step \(index)")
                XCTAssertTrue(steps[index].isFilled, "step \(index) follows the gap rules")
            }
        }
    }

    func testFortySecondPauseInAPositionsOnlyRecording() {
        let seconds = 1800
        let speeds = (0 ..< seconds).map { (900 ..< 940).contains($0) ? 0 : 1.3 }
        var sensors = VO2SimSensors.exact
        sensors.speedFault = .positionsOnly(wobbleMeters: 0)
        var input = VO2Fixtures.recorded(speeds: speeds, grades: Array(repeating: 6, count: seconds), heartRates: Array(repeating: 140, count: seconds), sensors: sensors)
        input.pauses = [VO2Pause(start: 900, end: 940)]
        XCTAssertFalse(input.hasChipSpeed)
        let fixture = VO2Fixtures.selection(input)
        let demands = fixture.model.demands(fixture.prior)
        XCTAssertTrue((180 ..< 188).allSatisfy { demands[$0] == VO2Units.standingCost }, "demand is 4.3 during the pause")
        for index in [170, 175, 179, 200, 205] {
            XCTAssertEqual(fixture.steps[index].horizontalSpeed ?? 0, 1.3, accuracy: 0.01, "walking speed at step \(index)")
        }
    }

    func testOneTwelveMeterPerSecondReadingKeepsItsBlockOut() {
        let clean = steadyWalk(seconds: 1800)
        var faulty = clean
        for index in faulty.fixes.indices where (1200 ..< 1205).contains(Int(faulty.fixes[index].time)) { faulty.fixes[index].chipSpeed = 12 }
        let before = VO2Fixtures.selection(clean)
        let after = VO2Fixtures.selection(faulty)
        XCTAssertEqual(before.selection.reasons[80], .compared, "the block would otherwise be compared")
        XCTAssertNotEqual(after.selection.reasons[80], .compared)
        for index in after.steps.indices where index != 240 {
            XCTAssertEqual(after.steps[index].horizontalSpeed ?? -1, before.steps[index].horizontalSpeed ?? -1, accuracy: 1e-9, "step \(index)")
        }
    }

    func testHikeAtWalkingSpeedOnAClimbWithHighCadenceUsesTheWalkingEquation() {
        let seconds = 900
        let input = VO2Fixtures.input(
            activity: .hike, speeds: Array(repeating: 1.2, count: seconds), grades: Array(repeating: 10, count: seconds),
            heartRates: Array(repeating: 140, count: seconds), cadence: 155
        )
        let steps = VO2StepBuilder(input: input).build()
        for step in steps.dropFirst(12) {
            guard case let .foot(_, _, gait) = step.workload else { return XCTFail("Expected a foot step, got \(step.workload)") }
            XCTAssertEqual(gait, .walk)
            XCTAssertFalse(step.isDoubtful)
        }
    }

    // MARK: The simulator's own pieces

    /// World B: level cost is the blend's, climbs add ACSM's grade term, and
    /// descents keep the blend's shape.
    func testWorldBClimbAddsTheACSMGradeTermToTheLevelBlend() {
        let position = VO2SimCost.designBlendPosition
        let level = VO2CostModel.walk(speed: 1.2, grade: 0)
        XCTAssertEqual(VO2SimCost.acsmClimb(1.2, 0, position: position), level, accuracy: 1e-9)
        XCTAssertEqual(VO2SimCost.acsmClimb(1.2, 10, position: position), level + 1.08 * 1.2 * 10, accuracy: 1e-9)
        XCTAssertEqual(VO2SimCost.acsmClimb(1.2, -10, position: position), VO2CostModel.walk(speed: 1.2, grade: -10), accuracy: 1e-9)
    }

    /// A run walks a climb it cannot run under the effort limit at the slowest
    /// running speed, and runs everywhere else; a walk never runs.
    func testRunnerWalksOnlyTheClimbsTooSteepToRun() {
        var random = VO2SimRandom(seed: 3)
        var truth = VO2SimTruth.draw(world: .a, random: &random)
        truth.runEconomy = 0
        truth.runHill = 0
        let plan = VO2SimWorkoutPlan(
            index: 0, id: "run", day: 0, activity: .run, route: .flat, isHard: false, hasStops: false, minutes: 30,
            seed: 1, vo2max: 42, economyShift: 0, steadyShare: nil, coasting: false, heartRateEdit: .none
        )
        let maker = VO2SimMotionMaker(truth: truth, plan: plan)
        let pacer = VO2SimPacer(truth: truth, plan: plan)
        let target = 0.7 * 42
        XCTAssertEqual(maker.gaitForStep(0, target: target, planned: .run, pacer: pacer), .run)
        XCTAssertEqual(maker.gaitForStep(25, target: target, planned: .run, pacer: pacer), .walk)
        XCTAssertEqual(maker.gaitForStep(25, target: target, planned: .walk, pacer: pacer), .walk)
    }

    /// With no sensor error the barometer reads the true height; with the
    /// default error, one reading's noise has the published SD.
    func testBarometerReadsTrueHeightWhenExactAndPublishedNoiseOtherwise() {
        let seconds = 20000
        let motion = VO2SimMotion(
            grades: Array(repeating: 10, count: seconds), speeds: Array(repeating: 1, count: seconds),
            gaits: Array(repeating: .walk, count: seconds), power: [], demands: Array(repeating: 0, count: seconds)
        )
        let exact = VO2SimRecorder(sensors: .exact, seed: 5).altitudes(motion)
        XCTAssertEqual(exact[100].meters, 0.1 * 100 + 0.05, accuracy: 1e-9)
        let noisy = VO2SimRecorder(sensors: VO2SimSensors(), seed: 5).altitudes(motion)
        let steps = zip(noisy.dropFirst(), noisy).map { $0.meters - $1.meters }
        let readingSD = VO2Statistics.standardDeviation(steps) / 2.0.squareRoot()
        XCTAssertEqual(readingSD, VO2SimSensors.barometerNoise / VO2SimSensors.pressurePerMeter, accuracy: 0.01)
    }
}
