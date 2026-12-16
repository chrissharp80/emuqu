@testable import Emuqu
import XCTest

/// Section 17.2 behavior rows about anchors, body data, weight, resting
/// heart rate and the shown range, checked on the state. Default suite.
extension VO2SimulationTests {
    // MARK: Anchors (section 9.5)

    func testLabValueTypedAsFourHundredTwentyIsNotApplied() {
        let state = VO2Fixtures.state()
        let anchor = VO2Fixtures.labTest(id: "typo", day: 0, vo2max: 420)
        XCTAssertEqual(VO2AnchorUpdate.apply(anchor, to: state), .failure(.valueOutOfRange))
    }

    func testRampTestThatCalculatesAboveNinetyIsNotApplied() {
        let state = VO2Fixtures.state(weightKg: 60)
        let watts = (95 - 3.5) * 60 / (1.74 * 6.12)
        XCTAssertGreaterThan(VO2AnchorUpdate.friend(watts: watts, massKg: 60), 90)
        XCTAssertEqual(VO2AnchorUpdate.apply(VO2Fixtures.rampTest(id: "high", day: 0, watts: watts), to: state), .failure(.valueOutOfRange))
    }

    /// Var(ρ) = 0.129² − 0.013² before the first ramp test, so everything but
    /// ρ ends as after one observation of v + b with SD 0.129.
    func testOneRampTestCountsAsAnObservationWithItsFormulaError() throws {
        let state = VO2Fixtures.state(weightKg: 70)
        let watts = (40 - 3.5) * 70 / (1.74 * 6.12)
        let anchor = VO2Fixtures.rampTest(id: "ramp", day: 0, watts: watts)
        let applied = try VO2AnchorUpdate.apply(anchor, to: state).get()
        let single = VO2AnchorUpdate.josephUpdate(state.belief, row: VO2AnchorUpdate.row([.logVO2max, .bikeOffset]), value: log(40), variance: 0.129 * 0.129)
        let rho = VO2Param.rampBias.rawValue
        for row in 0 ..< VO2Param.persistentCount where row != rho {
            XCTAssertEqual(applied.belief.mean.values[row], single.mean.values[row], accuracy: 1e-10, "mean \(row)")
            for column in 0 ..< VO2Param.persistentCount where column != rho {
                XCTAssertEqual(applied.belief.covariance[row, column], single.covariance[row, column], accuracy: 1e-12, "covariance \(row), \(column)")
            }
        }
    }

    func testFourRampTestsWithTheSameResultBarelyNarrowTheBikeRange() throws {
        for vo2max in [42.0, 60, 75, 89.9] {
            let watts = (vo2max - 3.5) * 70 / (1.74 * 6.12)
            var state = VO2Fixtures.state(weightKg: 70)
            var afterOne = 0.0
            for index in 0 ..< 4 {
                state = try VO2AnchorUpdate.apply(VO2Fixtures.rampTest(id: "ramp\(index)", day: 0, watts: watts), to: state).get()
                if index == 0 { afterOne = bikeSD(state) }
            }
            XCTAssertGreaterThanOrEqual(bikeSD(state), 0.9 * afterOne, "ramp tests at \(vo2max)")
        }
    }

    func bikeSD(_ state: VO2State) -> Double {
        let row = VO2AnchorUpdate.row([.logVO2max, .bikeOffset])
        return VO2Linear.dot(row, state.belief.covariance * row).squareRoot()
    }

    /// A first ramp test that would push ρ out of range is refused and leaves
    /// nothing behind; the next one is treated as the first.
    func testRejectedFirstRampTestLeavesTheSameStateAsOnlyTheSecond() throws {
        let walk = VO2Fixtures.shortWalk(id: "walk", day: 0)
        let person = VO2Fixtures.person(weights: stride(from: -60.0, through: 60, by: 7).map { VO2DatedValue(date: VO2Fixtures.date(day: $0), value: 70) })
        let lab = VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 60)
        let bad = VO2Anchor(id: "bad", date: VO2Fixtures.date(day: 1, hour: 10), kind: .rampTest(watts: (15.5 - 3.5) * 70 / (1.74 * 6.12)), altitudeMeters: nil)
        let good = VO2Anchor(id: "good", date: VO2Fixtures.date(day: 1, hour: 14), kind: .rampTest(watts: (48 - 3.5) * 70 / (1.74 * 6.12)), altitudeMeters: nil)
        let tight = VO2Fixtures.state(vo2max: 60, logSD: 0.03, weightKg: 70)
        XCTAssertEqual(VO2AnchorUpdate.apply(bad, to: tight), .failure(.pushesStateOutOfRange))
        let both = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [walk], anchors: [lab, bad, good]), inputs: [walk]), until: 3)
        let onlyGood = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [walk], anchors: [lab, good]), inputs: [walk]), until: 3)
        assertSameState(both.state, onlyGood.state)
        XCTAssertFalse(both.state.anchors.appliedIDs.contains("bad"))
        XCTAssertTrue(both.state.anchors.appliedIDs.contains("good"), "the second test is applied as the first ramp test")
    }

    // MARK: Body data (section 7.2)

    /// The waist answered long after history began: every snapshot equals one
    /// filter over all dates together, and every trend variance stays at or
    /// above zero.
    func testWaistAnsweredAfterHistoryMatchesOneFilterOverAllDates() throws {
        var person = VO2Fixtures.person(setupDay: 150)
        person.setup = VO2SetupAnswers(waistCm: 90, exerciseFrequency: 2, exerciseIntensity: 5, exerciseDuration: 1.5, answeredAt: nil)
        let anchors = [VO2Fixtures.labTest(id: "a", day: 0, vo2max: 40), VO2Fixtures.labTest(id: "b", day: 50, vo2max: 42), VO2Fixtures.labTest(id: "c", day: 120, vo2max: 41)]
        let engine = VO2Fixtures.engine(VO2Fixtures.history(person, anchors: anchors))
        let run = try built(engine, until: 170)
        let start = try VO2Start(person: person, calendar: VO2Fixtures.calendar).state(on: anchors[0].date, hasHistoryBeforeSetup: true).get()
        var joint = VO2JointBelief(belief: start.belief)
        var clock = start.date
        for event in engine.events(from: anchors[0].date, until: VO2Fixtures.date(day: 170), workouts: [], startingWeight: start.weightInUse) {
            joint.advance(days: event.date.timeIntervalSince(clock) / VO2State.secondsPerDay)
            clock = max(clock, event.date)
            applyJoint(event, to: &joint)
        }
        XCTAssertEqual(run.state.snapshots.count, joint.snapshotDates.count)
        for (index, snapshot) in run.state.snapshots.enumerated() {
            XCTAssertGreaterThanOrEqual(snapshot.variance, 0)
            XCTAssertEqual(snapshot.date, joint.snapshotDates[index])
            XCTAssertEqual(snapshot.mean, joint.snapshotMean(index), accuracy: 1e-10)
            XCTAssertEqual(snapshot.variance, joint.snapshotVariance(index), accuracy: 1e-10)
            let comparison = VO2TrendComparison(state: run.state, snapshot: snapshot, miss: 1)
            XCTAssertGreaterThanOrEqual(comparison.changeSD, 0)
        }
    }

    private func applyJoint(_ event: VO2Event, to joint: inout VO2JointBelief) {
        switch event.kind {
        case let .anchor(anchor):
            guard let observation = VO2AnchorUpdate.observation(anchor, massKg: 75) else { return }
            joint.observe(row: observation.row, value: observation.value, variance: observation.variance)
        case let .bodyData(value, variance):
            joint.observe(row: VO2AnchorUpdate.row([.logVO2max]), value: value, variance: variance)
        case .weeklySnapshot:
            joint.snapshot(on: event.date)
        case .weightShift, .firstResting, .workout:
            XCTFail("This history holds no weight shift, first resting reading or workout.")
        }
    }

    func testEveryWorkoutBeforeSetupDeletedStartsLikeANewInstall() throws {
        var person = VO2Fixtures.person(setupDay: 100)
        person.setup = VO2SetupAnswers(waistCm: 88, exerciseFrequency: 2, exerciseIntensity: 5, exerciseDuration: 1.5, answeredAt: nil)
        let remaining = VO2Fixtures.shortWalk(id: "after", day: 120)
        let kept = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [remaining]), inputs: [remaining]), until: 121)
        var newInstall = person
        newInstall.setupDate = VO2Fixtures.date(day: 115)
        let fresh = try built(VO2Fixtures.engine(VO2Fixtures.history(newInstall, inputs: [remaining]), inputs: [remaining]), until: 121)
        XCTAssertEqual(kept.state, fresh.state)
        let body = VO2Body(age: 40, isFemale: false, weightKg: 75, restingHeartRate: 60)
        let waist = try XCTUnwrap(VO2BodyData.waist(body, answers: person.setup))
        XCTAssertEqual(kept.state.logVO2max, waist.logValue, accuracy: 1e-12, "the waist equation is the start, with no later observation")
    }

    // MARK: Weight and resting heart rate (sections 4.5 and 7.4)

    func testWeightShiftBelowTheFloorStopsAtTheLimitAndLeavesTheTrend() throws {
        let state = VO2Fixtures.state(vo2max: 12.5, weightKg: 75).takingSnapshot(at: VO2Fixtures.date(day: 0))
        let shifted = state.shiftingWeight(to: 100)
        XCTAssertEqual(shifted.logVO2max, log(12.0), accuracy: 1e-12, "v stops at its limit")
        XCTAssertEqual(shifted.weightTotal, log(12.0) - log(12.5), accuracy: 1e-12, "ω counts only the part applied")
        let snapshot = try XCTUnwrap(shifted.snapshots.first)
        XCTAssertEqual(VO2TrendComparison(state: shifted, snapshot: snapshot, miss: 1).change, 0, accuracy: 1e-9)
    }

    func testRestingSourceSwitchMovesNeitherTheNumberNorTheTrend() throws {
        var person = VO2Fixtures.person()
        person.appleResting = stride(from: -60.0, through: 0, by: 7).map { VO2DatedValue(date: VO2Fixtures.date(day: $0), value: 60) }
        person.overnightLows = stride(from: -60.0, through: 200, by: 1).map { VO2DatedValue(date: VO2Fixtures.date(day: $0), value: 65) }
        var state = VO2Fixtures.state().takingSnapshot(at: VO2Fixtures.date(day: 0))
        state.restingSource = .appleHealthResting
        state.lastRestingValue = 60
        state.belief.mean[.restingOffset] = 1
        let switched = VO2RestingSwitch(person: person).resting(on: VO2Fixtures.date(day: 100), state: state)
        XCTAssertEqual(switched.value, 70, "the overnight low plus 5 bpm")
        XCTAssertEqual(switched.state.restingSource, .overnightLow)
        XCTAssertEqual(switched.state.belief.mean[.restingOffset], -9, accuracy: 1e-12, "R + o is carried across")
        XCTAssertEqual(switched.state.logVO2max, state.logVO2max)
        let index = VO2Param.restingOffset.rawValue
        XCTAssertEqual(switched.state.belief.covariance[index, index] - state.belief.covariance[index, index], 9, accuracy: 1e-12)
        let snapshot = try XCTUnwrap(switched.state.snapshots.first)
        let trend = VO2TrendComparison(state: switched.state, snapshot: snapshot, miss: 1)
        XCTAssertEqual(trend.change, 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(trend.changeSD, 0)
    }

    // MARK: Workouts that do not match, and the shown range (sections 9.3 and 13)

    func testMismatchInflationThroughACheckpointRaisesVarianceOnce() throws {
        let state = VO2Fixtures.state()
        let first = state.inflatingAfterMismatch(on: VO2Fixtures.date(day: 0))
        let continuous = first.inflatingAfterMismatch(on: VO2Fixtures.date(day: 10))
        let stored = try JSONDecoder().decode(VO2State.self, from: JSONEncoder().encode(first))
        let replayed = stored.inflatingAfterMismatch(on: VO2Fixtures.date(day: 10))
        XCTAssertEqual(replayed, continuous)
        XCTAssertEqual(replayed.logVO2maxVariance - state.logVO2maxVariance, 0.02 * 0.02, accuracy: 1e-15)
        let later = replayed.inflatingAfterMismatch(on: VO2Fixtures.date(day: 15))
        XCTAssertEqual(later.logVO2maxVariance - state.logVO2maxVariance, 2 * 0.02 * 0.02, accuracy: 1e-15, "again after 14 days")
    }

    func testTenWorkoutsMissingByTwiceTheExpectedWidenTheRangeOnly() {
        var state = VO2Fixtures.state()
        let day = VO2Fixtures.date(day: 0)
        let normal = VO2Display.value(state, on: day, calendar: VO2Fixtures.calendar, onMedication: false)
        for _ in 0 ..< 10 { state = state.recordingMiss(4) }
        let missing = VO2Display.value(state, on: day, calendar: VO2Fixtures.calendar, onMedication: false)
        XCTAssertEqual(missing.logSD, 2 * normal.logSD, accuracy: 1e-12)
        XCTAssertEqual(missing.vo2max, normal.vo2max, "the number is never switched")
        for _ in 0 ..< 10 { state = state.recordingMiss(1) }
        let recovered = VO2Display.value(state, on: day, calendar: VO2Fixtures.calendar, onMedication: false)
        XCTAssertEqual(recovered.logSD, normal.logSD, accuracy: 1e-12, "the range returns once the misses stop")
    }

    /// However many nearly identical walks are added, without outside
    /// evidence the range never claims less than 0.10.
    func testRangeNeverClaimsLessThanTheFloorWithoutALabTest() {
        var state = VO2Fixtures.state()
        state.belief.covariance[0, 0] = 1e-8
        let day = VO2Fixtures.date(day: 0)
        XCTAssertEqual(VO2Display.value(state, on: day, calendar: VO2Fixtures.calendar, onMedication: false).logSD, 0.10, accuracy: 1e-12)
        state.anchors.latestRampTest = day
        XCTAssertEqual(VO2Display.value(state, on: day, calendar: VO2Fixtures.calendar, onMedication: false).logSD, 0.10, accuracy: 1e-12, "a ramp test does not lower the floor")
        state.anchors.latestLabTest = day
        XCTAssertEqual(VO2Display.value(state, on: day, calendar: VO2Fixtures.calendar, onMedication: false).logSD, (1e-8 + 0.0025).squareRoot(), accuracy: 1e-12)
    }

    // MARK: A treadmill lab start without a resting heart rate (section 11)

    private func labStartPerson(restingFromDay first: Double) -> VO2Person {
        var person = VO2Fixtures.person()
        person.appleResting = person.appleResting.filter { $0.date >= VO2Fixtures.date(day: first) }
        return person
    }

    /// The state starts on the test with no `j`, and the first resting heart
    /// rate adds exactly `j` to the economy terms.
    func testATreadmillLabStartsWithoutRestingAndTheFirstReadingAddsJ() throws {
        // The fixture's weekly readings fall on day 27 and day 34; the first
        // one kept is day 34.
        let person = labStartPerson(restingFromDay: 28)
        let engine = VO2Fixtures.engine(VO2Fixtures.history(person, anchors: [VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 45)]))
        let before = try built(engine, until: 33)
        XCTAssertTrue(before.state.awaitingFirstResting)
        XCTAssertTrue(before.state.anchors.appliedIDs.contains("lab"))
        XCTAssertNil(before.state.restingSource)
        let after = try built(engine, until: 35)
        XCTAssertFalse(after.state.awaitingFirstResting)
        XCTAssertEqual(after.state.restingSource, .appleHealthResting)
        let firstDay = VO2Fixtures.date(day: 34)
        let maximum = try XCTUnwrap(VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: firstDay, calendar: VO2Fixtures.calendar))
        let j = VO2StartingBelief.maxHeartRateDoubt(sd: VO2MaxHeartRatePolicy.sd(person.maxHeartRate), maxHeartRate: maximum, restingHeartRate: 60)
        let pair = (VO2Param.walkEconomy.rawValue, VO2Param.runEconomy.rawValue)
        XCTAssertEqual(after.state.belief.covariance[pair.0, pair.1] - before.state.belief.covariance[pair.0, pair.1], j, accuracy: 1e-12)
    }

    /// A workout before the first resting reading is processed with that
    /// reading and with `j` already added, as it would be live.
    func testAWorkoutBeforeTheFirstRestingReadingGetsJFirst() throws {
        let walk = VO2Fixtures.shortWalk(id: "walk", day: 10)
        let engine = VO2Fixtures.engine(
            VO2Fixtures.history(labStartPerson(restingFromDay: 28), inputs: [walk], anchors: [VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 45)]),
            inputs: [walk]
        )
        let run = try built(engine, until: 40)
        XCTAssertFalse(run.state.awaitingFirstResting)
        let record = try XCTUnwrap(run.records.first { $0.id == "walk" })
        XCTAssertNotEqual(record.outcome, .invalidInput(.restingHeartRate))
    }

    /// Without a treadmill lab test, no resting heart rate means no start.
    func testWithoutALabTestAMissingRestingHeartRateStopsTheStart() {
        var person = VO2Fixtures.person()
        person.appleResting = []
        let engine = VO2Fixtures.engine(VO2Fixtures.history(person, anchors: [VO2Fixtures.rampTest(id: "ramp", day: 0, watts: 250)]))
        guard case .failure(.missingInput(.restingHeartRate)) = engine.build(until: VO2Fixtures.date(day: 10)) else { return XCTFail("expected no start") }
    }
}
