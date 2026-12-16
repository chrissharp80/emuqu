@testable import Emuqu
import XCTest

/// The state arithmetic of sections 4.1, 7.2, 7.4, 9.4, 12 and 13.
extension VO2EquationTests {
    // MARK: Snapshots (section 12)

    /// B = P0⁻¹·C, v_s += Bᵀ(x1 − x0), S −= Bᵀ(P0 − P1)B, C = P1·B must equal
    /// one filter over the state and every snapshot together.
    func testSnapshotCarryAlongMatchesOneUpdateOverAllDates() throws {
        var state = VO2Fixtures.state(vo2max: 42, logSD: 0.2)
        var joint = VO2JointBelief(belief: state.belief)
        state = state.takingSnapshot(at: state.date)
        joint.snapshot(on: state.date)
        for (index, day) in [10.0, 24, 40].enumerated() {
            let anchor = VO2Fixtures.labTest(id: "lab\(index)", day: day, vo2max: 40 + 3 * Double(index))
            joint.advance(days: anchor.date.timeIntervalSince(state.date) / VO2State.secondsPerDay)
            state = state.advanced(to: anchor.date)
            if index == 1 {
                state = state.takingSnapshot(at: anchor.date)
                joint.snapshot(on: anchor.date)
            }
            let observation = try XCTUnwrap(VO2AnchorUpdate.observation(anchor, massKg: 75))
            state = try VO2AnchorUpdate.apply(anchor, to: state).get()
            joint.observe(row: observation.row, value: observation.value, variance: observation.variance)
        }
        assertEqual(state.belief.mean.values, joint.persistentMean, accuracy: 1e-10)
        XCTAssertEqual(state.snapshots.count, 2)
        for (index, snapshot) in state.snapshots.enumerated() {
            XCTAssertEqual(snapshot.mean, joint.snapshotMean(index), accuracy: 1e-10)
            XCTAssertEqual(snapshot.variance, joint.snapshotVariance(index), accuracy: 1e-10)
            assertEqual(snapshot.crossCovariance, joint.snapshotCross(index), accuracy: 1e-10)
        }
    }

    func testSnapshotThenAnUpdateAtTheSameTimestampKeepsTrendVarianceAtZeroOrAbove() throws {
        let day = VO2Fixtures.date(day: 7)
        var state = VO2Fixtures.state(vo2max: 42, logSD: 0.2).advanced(to: day).takingSnapshot(at: day)
        let anchor = VO2Anchor(id: "same", date: day, kind: .labTreadmill(vo2max: 47), altitudeMeters: nil)
        state = try VO2AnchorUpdate.apply(anchor, to: state).get()
        let snapshot = try XCTUnwrap(state.snapshots.last)
        XCTAssertGreaterThanOrEqual(snapshot.variance, 0)
        XCTAssertEqual(snapshot.variance, state.logVO2maxVariance, accuracy: 1e-12, "a snapshot taken just before is the state itself")
        let comparison = VO2TrendComparison(state: state, snapshot: snapshot, miss: 1)
        XCTAssertTrue(comparison.z.isFinite)
        XCTAssertGreaterThanOrEqual(comparison.changeSD, 0)
    }

    // MARK: Range scale factor (section 13)

    func testMissFactorGrowsFromOneAndIsCappedAtTwo() {
        XCTAssertEqual(VO2Display.missFactor(Array(repeating: 9, count: 9)), 1, "fewer than ten workouts")
        XCTAssertEqual(VO2Display.missFactor(Array(repeating: 0.5, count: 10)), 1, accuracy: 1e-12)
        XCTAssertEqual(VO2Display.missFactor(Array(repeating: 2.25, count: 10)), 1.5, accuracy: 1e-12)
        XCTAssertEqual(VO2Display.missFactor(Array(repeating: 4, count: 10)), 2, accuracy: 1e-12)
        XCTAssertEqual(VO2Display.missFactor(Array(repeating: 9, count: 10)), 2, accuracy: 1e-12)
        XCTAssertEqual(VO2Display.missFactor([100] + Array(repeating: 2.25, count: 10)), 1.5, accuracy: 1e-12, "only the last ten count")
    }

    // MARK: Duplicates (section 4.1)

    private func summary(_ id: String, minutes: ClosedRange<Double>, profile: VO2RecordingProfile = .imported, blocks: Int = 100) -> VO2WorkoutSummary {
        let base = VO2Fixtures.date(day: 0, hour: 8)
        return VO2WorkoutSummary(
            id: id, start: base.addingTimeInterval(minutes.lowerBound * 60), end: base.addingTimeInterval(minutes.upperBound * 60),
            profile: profile, validHeartRateBlocks: blocks
        )
    }

    private func orders(_ items: [VO2WorkoutSummary]) -> [[VO2WorkoutSummary]] {
        guard items.count == 3 else { return [items] }
        let (first, second, third) = (items[0], items[1], items[2])
        return [[first, second, third], [first, third, second], [second, first, third], [second, third, first], [third, first, second], [third, second, first]]
    }

    func testThreeOverlappingCopiesKeepTheSameOneInAnyOrder() {
        let copies = [
            summary("a", minutes: 0 ... 60, blocks: 200), summary("b", minutes: 1 ... 60, profile: .native, blocks: 150),
            summary("c", minutes: 0 ... 59, blocks: 240)
        ]
        for order in orders(copies) {
            XCTAssertEqual(VO2Duplicates.kept(order), ["b"], "native first")
        }
        let imported = [summary("a", minutes: 0 ... 60, blocks: 200), summary("c", minutes: 0 ... 59, blocks: 240)]
        XCTAssertEqual(VO2Duplicates.kept(imported), ["c"], "then the most valid heart-rate blocks")
        let tied = [summary("z", minutes: 0 ... 60), summary("y", minutes: 0 ... 60)]
        XCTAssertEqual(VO2Duplicates.kept(tied), ["y"], "then the lowest identifier")
    }

    func testAWorkoutThatLinksTwoOthersMakesOneGroup() {
        let first = summary("x", minutes: 0 ... 60)
        let link = summary("y", minutes: 25 ... 85)
        let last = summary("z", minutes: 50 ... 110)
        XCTAssertEqual(VO2Duplicates.kept([first, last]), ["x", "z"], "a 10-minute overlap is not a match")
        let groups = orders([first, link, last]).map { VO2Duplicates.kept($0) }
        XCTAssertTrue(groups.allSatisfy { $0 == ["x"] }, "linked through y, the three form one group whatever the order: \(groups)")
    }

    // MARK: Maximum heart rate question (section 9.4)

    private func strapRun(highFrom start: Int, seconds: Int, high: Double = 183, wrist: Bool = false) -> [VO2HeartRateReading] {
        (0 ..< 200).map { second in
            let isHigh = (start ..< start + seconds).contains(second)
            return VO2HeartRateReading(start: Double(second), end: Double(second), bpm: isHigh ? high : 160, isWrist: wrist, correctedBeatShare: nil)
        }
    }

    func testStrapHoldingThirtySecondsAboveTheMaximumAsksAtAnyStartingSecond() {
        for offset in 0 ..< 60 {
            XCTAssertEqual(VO2MaxHeartRateQuestion.offeredReading(strapRun(highFrom: 40 + offset, seconds: 30), maximum: 175), 183, "start +\(offset) s")
        }
    }

    func testStrapHoldingFifteenSecondsAboveTheMaximumNeverAsks() {
        for offset in 0 ..< 15 {
            XCTAssertNil(VO2MaxHeartRateQuestion.offeredReading(strapRun(highFrom: 40 + offset, seconds: 15), maximum: 175), "start +\(offset) s")
        }
    }

    func testWristReadingsNeverAsk() {
        XCTAssertNil(VO2MaxHeartRateQuestion.offeredReading(strapRun(highFrom: 40, seconds: 60, wrist: true), maximum: 175))
    }

    /// After "No" to 183 the app asks only about a higher reading, so the
    /// question is put against the higher of the maximum and the refused value.
    func testRefusedReadingMovesTheQuestionUp() {
        let refused = 183.0
        let threshold = max(175, refused)
        XCTAssertNil(VO2MaxHeartRateQuestion.offeredReading(strapRun(highFrom: 40, seconds: 30, high: 183), maximum: threshold))
        XCTAssertNil(VO2MaxHeartRateQuestion.offeredReading(strapRun(highFrom: 40, seconds: 30, high: 181), maximum: threshold))
        XCTAssertEqual(VO2MaxHeartRateQuestion.offeredReading(strapRun(highFrom: 40, seconds: 30, high: 186), maximum: threshold), 186)
    }

    // MARK: Weight in use (section 7.4)

    func testOneOddWeightReadingDoesNotShiftTheWeightInUse() {
        let readings = (-30 ... 30).map { day in VO2DatedValue(date: VO2Fixtures.date(day: Double(day), hour: 7), value: day == 10 ? 75 : 80) }
        let changes = VO2WeightSchedule.changes(readings, from: VO2Fixtures.date(day: 0), through: VO2Fixtures.date(day: 30), calendar: VO2Fixtures.calendar, startingWeight: 80)
        XCTAssertEqual(changes, [])
        XCTAssertEqual(VO2WeightSchedule.stableWeight(readings, on: VO2Fixtures.date(day: 11)), 80)
    }

    /// The 14-day median passes through 78 on its way down, so the weight in
    /// use moves twice, each time by more than 1 percent, and ends at 76.
    func testSustainedWeightChangeShiftsTheStateAndItsTotalTogether() throws {
        let readings = (-30 ... 40).map { day in VO2DatedValue(date: VO2Fixtures.date(day: Double(day), hour: 7), value: day < 10 ? 80 : 76) }
        let changes = VO2WeightSchedule.changes(readings, from: VO2Fixtures.date(day: 0), through: VO2Fixtures.date(day: 40), calendar: VO2Fixtures.calendar, startingWeight: 80)
        let change = try XCTUnwrap(changes.last)
        XCTAssertEqual(change.value, 76)
        XCTAssertTrue(changes.allSatisfy { $0.date >= VO2Fixtures.date(day: 10) })
        let state = VO2Fixtures.state(weightKg: 80)
        let shifted = state.shiftingWeight(to: change.value)
        XCTAssertEqual(shifted.logVO2max - state.logVO2max, log(80.0 / 76), accuracy: 1e-12)
        XCTAssertEqual(shifted.weightTotal, log(80.0 / 76), accuracy: 1e-12)
        XCTAssertEqual(shifted.logVO2maxVariance - state.logVO2maxVariance, 0.01 * 0.01, accuracy: 1e-15)
        XCTAssertEqual(shifted.weightInUse, 76)
    }

    // MARK: Body data (section 7.2)

    /// A start with log SD 0.30 and the later waist observation together are
    /// exactly as certain as the waist equation alone, at an estimate of 20.
    func testWidenedWaistObservationNeverAddsCertainty() {
        for sd in [5.7, 5.14] {
            let waist = VO2BodyEstimate(value: 20, sd: sd)
            let widened = VO2BodyData.widenedLogSD(waist: waist)
            let start = VO2Belief(mean: VO2Vector(values: [log(30)]), covariance: VO2Matrix.diagonal([0.30 * 0.30]))
            let combined = VO2AnchorUpdate.josephUpdate(start, row: [1], value: waist.logValue, variance: widened * widened)
            XCTAssertEqual(combined.covariance[0, 0], pow(sd / 20, 2), accuracy: 1e-12)
        }
    }

    func testWaistAnsweredWithOneActivityQuestionBlankUsesTheBasicEquation() {
        var person = VO2Fixtures.person()
        person.setup = VO2SetupAnswers(waistCm: 85, exerciseFrequency: 2, exerciseIntensity: nil, exerciseDuration: 1.5, answeredAt: nil)
        XCTAssertFalse(person.setup.hasWaistEquation)
        let body = VO2Body(age: 40, isFemale: false, weightKg: 75, restingHeartRate: 60)
        let start = VO2Start(person: person, calendar: VO2Fixtures.calendar).startingEstimate(body, hasHistoryBeforeSetup: false)
        let basic = VO2BodyData.basic(body)
        XCTAssertEqual(start.logValue, basic.logValue, accuracy: 1e-12)
        XCTAssertEqual(start.logSD, 7.2 / basic.value, accuracy: 1e-12)
    }
}
