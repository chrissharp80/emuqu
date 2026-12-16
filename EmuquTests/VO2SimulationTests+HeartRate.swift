@testable import Emuqu
import XCTest

/// Section 17.2 behavior rows about heart-rate readings and the maximum,
/// checked through section 8's block rules. No solve; default suite.
extension VO2SimulationTests {
    /// Imported heart rate as back-to-back values that each span 25 s.
    func spanReadings(seconds: Int, bpm: Double = 140) -> [VO2HeartRateReading] {
        stride(from: 0, to: seconds - 24, by: 25).map { VO2HeartRateReading(start: Double($0), end: Double($0 + 25), bpm: bpm, isWrist: false, correctedBeatShare: nil) }
    }

    func testImportedBackToBackSpansCountNothingMissingAndCompareEachOnce() {
        var sensors = VO2SimSensors.exact
        sensors.profile = .imported
        var input = VO2Fixtures.recorded(speeds: Array(repeating: 1.3, count: 1800), grades: Array(repeating: 8, count: 1800), heartRates: Array(repeating: 140, count: 1800), sensors: sensors)
        input.heartRates = spanReadings(seconds: 1800)
        let fixture = VO2Fixtures.selection(input)
        XCTAssertEqual(fixture.selection.missingHeartRateShare, 0, "no block counts as missing heart rate")
        let compared = fixture.selection.comparisons.flatMap(\.readings)
        XCTAssertFalse(compared.isEmpty)
        XCTAssertEqual(compared.count, Set(compared.map(\.start)).count, "each value is compared once")
        XCTAssertTrue(fixture.selection.comparisons.allSatisfy { $0.heartRateNoise == 5 })
    }

    func testReadingThatCoversAFilledStepIsNotUsed() {
        var sensors = VO2SimSensors.exact
        sensors.profile = .imported
        var input = VO2Fixtures.recorded(speeds: Array(repeating: 1.3, count: 1800), grades: Array(repeating: 8, count: 1800), heartRates: Array(repeating: 140, count: 1800), sensors: sensors)
        input.heartRates = spanReadings(seconds: 1800)
        for index in input.fixes.indices where (1000 ..< 1005).contains(Int(input.fixes[index].time)) { input.fixes[index].chipSpeed = nil }
        let fixture = VO2Fixtures.selection(input)
        XCTAssertTrue(fixture.steps[200].isFilled)
        let compared = fixture.selection.comparisons.flatMap(\.readings)
        XCTAssertFalse(compared.contains { $0.start == 1000 }, "the value spanning 1000–1025 s covers the filled step")
        XCTAssertTrue(compared.contains { $0.start == 1100 }, "its neighbors still compare")
    }

    func testStrapDropoutToWristChangesTheNoiseAtTheDropout() {
        var input = steadyWalk(seconds: 2400)
        input.heartRates = VO2Fixtures.strap(from: 0, to: 1200, bpm: 140) + VO2Fixtures.strap(from: 1200, to: 2400, bpm: 140, wrist: true)
        let fixture = VO2Fixtures.selection(input)
        let before = fixture.selection.comparisons.filter { fixture.blockStart($0.block) < 1200 }
        let after = fixture.selection.comparisons.filter { fixture.blockStart($0.block) >= 1200 }
        XCTAssertFalse(before.isEmpty)
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(before.allSatisfy { $0.heartRateNoise == 3 }, "strap")
        XCTAssertTrue(after.allSatisfy { $0.heartRateNoise == 5 }, "wrist from the dropout on")
        let wristHigh = VO2Fixtures.strap(from: 0, to: 1200, bpm: 150) + VO2Fixtures.strap(from: 1200, to: 1300, bpm: 200, wrist: true)
        XCTAssertNil(VO2MaxHeartRateQuestion.offeredReading(wristHigh, maximum: 175), "wrist readings never raise the question")
    }

    func testBarometerTraceFromZeroOnATrailAtTwoThousandMeters() {
        var input = VO2Fixtures.input(activity: .hike, speeds: Array(repeating: 1.2, count: 900), grades: Array(repeating: 10, count: 900), heartRates: Array(repeating: 140, count: 900))
        input.medianAltitude = 2000
        XCTAssertEqual(input.altitudes.first?.meters ?? -1, 0, accuracy: 0.1, "the barometer trace starts at 0")
        let fixture = VO2Fixtures.selection(input)
        XCTAssertEqual(fixture.model.altitudeFactor, 0.893, accuracy: 0.0005)
    }

    /// Live passes and the final pass build the same untagged hike with the
    /// same surface and, away from the live end's half window, the same demand.
    func testUntaggedHikeHasTheSameSurfaceAndDemandLiveAndInHistory() {
        let seconds = 2400
        let input = VO2Fixtures.input(
            activity: .hike, speeds: (0 ..< seconds).map { 1.1 + 0.2 * sin(Double($0) / 200) }, grades: (0 ..< seconds).map { 8 * sin(Double($0) / 300) },
            heartRates: Array(repeating: 140, count: seconds)
        )
        XCTAssertNil(input.surfaceTag)
        XCTAssertEqual(input.surface, .assumedTrail)
        let live = truncated(input, at: 1200)
        XCTAssertEqual(live.surface, input.surface)
        let full = VO2Fixtures.selection(input)
        let partial = VO2Fixtures.selection(live)
        let fullDemands = full.model.demands(full.prior)
        let liveDemands = partial.model.demands(partial.prior)
        for index in 0 ..< 240 - VO2StepBuilder.positionSmoothingHalfWidth {
            XCTAssertEqual(liveDemands[index], fullDemands[index], accuracy: 1e-9, "step \(index)")
        }
    }

    func truncated(_ input: VO2WorkoutInput, at seconds: Double) -> VO2WorkoutInput {
        var copy = input
        copy.clockDuration = seconds
        copy.fixes = input.fixes.filter { $0.time < seconds }
        copy.altitudes = input.altitudes.filter { $0.time < seconds }
        copy.heartRates = input.heartRates.filter { $0.end < seconds }
        copy.cadence = input.cadence.filter { $0.time < seconds }
        copy.power = input.power.filter { $0.time < seconds }
        return copy
    }

    /// 183 refused, maximum 175, then a later workout holding 181: no
    /// question, and the 181 blocks are not compared.
    func testRefusedReadingKeepsLaterBlocksAboveTheMaximumOut() {
        var input = steadyWalk(seconds: 2400)
        input.heartRates = VO2Fixtures.strap(from: 0, to: 1200, bpm: 150) + VO2Fixtures.strap(from: 1200, to: 1500, bpm: 181) + VO2Fixtures.strap(from: 1500, to: 2400, bpm: 150)
        XCTAssertNil(VO2MaxHeartRateQuestion.offeredReading(input.heartRates, maximum: max(175, 183)))
        let fixture = VO2Fixtures.selection(input, context: VO2Fixtures.context(maximum: 175, refused: 183))
        XCTAssertTrue((80 ..< 100).allSatisfy { fixture.selection.reasons[$0] == .aboveRefusedMaximum })
        XCTAssertFalse(fixture.selection.comparisons.contains { (80 ..< 100).contains($0.block) })
        XCTAssertEqual(fixture.selection.missingHeartRateShare, 0, "they are invalid, not missing")
    }

    /// Answering No after later workouts were processed: the comparisons, and
    /// so the solve and the state, are those of a recording that never had
    /// the rejected blocks.
    func testAnsweringNoMatchesARecordingWithoutTheRejectedBlocks() {
        var input = steadyWalk(seconds: 2400)
        input.heartRates = VO2Fixtures.strap(from: 0, to: 1200, bpm: 150) + VO2Fixtures.strap(from: 1200, to: 1500, bpm: 183) + VO2Fixtures.strap(from: 1500, to: 2400, bpm: 150)
        var without = input
        without.heartRates = input.heartRates.filter { !(1200 ..< 1500).contains($0.start) }
        let refused = VO2Fixtures.selection(input, context: VO2Fixtures.context(maximum: 175, refused: 183))
        let never = VO2Fixtures.selection(without, context: VO2Fixtures.context(maximum: 175))
        XCTAssertFalse(refused.selection.comparisons.isEmpty)
        XCTAssertEqual(refused.selection.comparisons, never.selection.comparisons)
        XCTAssertLessThanOrEqual(never.selection.missingHeartRateShare, VO2WorkoutUpdater.worstMissingHeartRate)
    }

    func testMaximumInUseEqualsTheSettingAndFallsBackToTheAgeFormula() throws {
        let setOn = VO2Fixtures.date(day: 0)
        let setting = VO2MaxHeartRateSetting(value: 175, source: .typedOrAccepted, setOn: setOn, highestRefused: 183)
        let birthday = VO2SimClock.birthday(age: 50, before: setOn)
        XCTAssertEqual(VO2MaxHeartRatePolicy.value(setting, birthday: birthday, on: VO2Fixtures.date(day: 30), calendar: VO2Fixtures.calendar), 175)
        let yearBefore = try XCTUnwrap(VO2MaxHeartRatePolicy.value(setting, birthday: birthday, on: setOn.addingTimeInterval(-VO2MaxHeartRatePolicy.secondsPerYear), calendar: VO2Fixtures.calendar))
        XCTAssertEqual(yearBefore, 175.7, accuracy: 1e-9, "0.7 bpm per year before the date it was set")
        let blank = VO2MaxHeartRateSetting(value: nil, source: .ageFormula, setOn: nil, highestRefused: nil)
        let fiveYearsAgo = setOn.addingTimeInterval(-5 * VO2MaxHeartRatePolicy.secondsPerYear)
        XCTAssertEqual(VO2MaxHeartRatePolicy.value(blank, birthday: birthday, on: fiveYearsAgo, calendar: VO2Fixtures.calendar), 177)
        XCTAssertEqual(Double(MaxHeartRate.tanaka(age: 45)), 177)
        XCTAssertEqual(VO2MaxHeartRatePolicy.sd(blank), 10)
        XCTAssertEqual(VO2MaxHeartRatePolicy.sd(setting), 5)
    }

    func testInvalidInputsAreNamedAndNeverSolved() {
        let input = steadyWalk(seconds: 1800)
        let cases: [(VO2WorkoutContext, VO2InputField)] = [
            (VO2Fixtures.context(weightKg: 0), .weight), (VO2Fixtures.context(resting: 60, maximum: 95), .maxHeartRate),
            (VO2Fixtures.context(resting: 140), .restingHeartRate), (VO2Fixtures.context(maximum: 240), .maxHeartRate)
        ]
        for (context, field) in cases {
            let result = VO2WorkoutUpdater(input: input, context: context, belief: VO2Fixtures.belief(), effortScale: 1).update()
            XCTAssertEqual(result.outcome, .invalidInput(field))
            XCTAssertNil(result.solution)
        }
        var person = VO2Fixtures.person()
        person.weights = [VO2DatedValue(date: VO2Fixtures.date(day: -10), value: 0)]
        let start = VO2Start(person: person, calendar: VO2Fixtures.calendar).state(on: VO2Fixtures.date(day: 0), hasHistoryBeforeSetup: false)
        XCTAssertEqual(start.map(\.date), .failure(.missingInput(.weight)))
    }
}
