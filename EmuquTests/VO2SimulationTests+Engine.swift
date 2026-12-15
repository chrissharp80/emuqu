@testable import Emuqu
import XCTest

/// Section 17.2 behavior rows about whole histories, through `VO2Engine`.
/// Workouts here are short walks the engine records but never solves, and
/// anchors are linear, so these run in the default suite.
extension VO2SimulationTests {
    func built(_ engine: VO2Engine, until day: Double) throws -> VO2Run {
        try engine.build(until: VO2Fixtures.date(day: day)).get()
    }

    /// Mean, covariance and anchors equal to rounding; elapsed time committed
    /// in two pieces differs from one piece only in the last bits.
    func assertSameState(_ lhs: VO2State, _ rhs: VO2State, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.belief.mean.values.count, rhs.belief.mean.values.count, file: file, line: line)
        for (left, right) in zip(lhs.belief.mean.values + lhs.belief.covariance.storage, rhs.belief.mean.values + rhs.belief.covariance.storage) {
            XCTAssertEqual(left, right, accuracy: 1e-12, file: file, line: line)
        }
        XCTAssertEqual(lhs.anchors, rhs.anchors, file: file, line: line)
        XCTAssertEqual(lhs.weightInUse, rhs.weightInUse, file: file, line: line)
    }

    func testSameWorkoutOrAnchorSuppliedTwiceLeavesTheStateAsOnce() throws {
        let person = VO2Fixtures.person()
        let walk = VO2Fixtures.shortWalk(id: "walk", day: 3)
        let lab = VO2Fixtures.labTest(id: "lab", day: 1, vo2max: 44)
        let once = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [walk], anchors: [lab]), inputs: [walk]), until: 20)
        let twice = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [walk, walk], anchors: [lab, lab]), inputs: [walk]), until: 20)
        XCTAssertEqual(once.state, twice.state)
        XCTAssertEqual(twice.records.count, 1)
    }

    func testOneHundredTwentyDaysWithoutAWorkoutWidenTheRangeAndKeepTheNumber() throws {
        let engine = VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(), anchors: [VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 44)]))
        let early = try built(engine, until: 10)
        let late = try built(engine, until: 130)
        let before = VO2Display.value(early.state, on: VO2Fixtures.date(day: 10), calendar: VO2Fixtures.calendar, onMedication: false)
        let after = VO2Display.value(late.state, on: VO2Fixtures.date(day: 130), calendar: VO2Fixtures.calendar, onMedication: false)
        XCTAssertGreaterThan(after.logSD, before.logSD)
        XCTAssertEqual(after.vo2max, before.vo2max, accuracy: 1e-9)
        let carried = VO2Display.value(early.state, on: VO2Fixtures.date(day: 130), calendar: VO2Fixtures.calendar, onMedication: false)
        XCTAssertEqual(carried.logSD, after.logSD, accuracy: 1e-12, "the range widens on its own while nothing is recorded")
    }

    func testLabTestBeforeAnyWorkoutIsShownWithItsDate() throws {
        let lab = VO2Fixtures.labTest(id: "lab", day: 5, vo2max: 45)
        let later = VO2Fixtures.shortWalk(id: "later", day: 10)
        let alone = try built(VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(), anchors: [lab])), until: 6)
        let shown = VO2Display.value(alone.state, on: VO2Fixtures.date(day: 6), calendar: VO2Fixtures.calendar, onMedication: false)
        XCTAssertEqual(shown.stage, .anchoredByLabTest(lab.date))
        XCTAssertLessThan(shown.logSD, VO2Display.floorWithoutLabTest, "a lab test removes the floor")
        XCTAssertLessThan(shown.lower, shown.vo2max)
        XCTAssertGreaterThan(shown.upper, shown.vo2max)
        let withWorkouts = try built(VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(), inputs: [later], anchors: [lab]), inputs: [later]), until: 6)
        XCTAssertEqual(withWorkouts.state, alone.state, "workouts that arrive later do not change the state up to them")
    }

    func testNewInstallShowsTheStartingEstimateAndTheFirstUsableWorkoutChangesIt() throws {
        var random = VO2SimRandom(seed: 0x7_0001)
        var truth = VO2SimTruth.draw(world: .a, random: &random)
        truth.age = 40
        truth.isFemale = false
        truth.weightKg = 75
        truth.restingMeasured = 60
        truth.restingOffset = 0
        truth.maxHeartRate = 180
        truth.startVO2max = 43
        let person = VO2Fixtures.person()
        let empty = try built(VO2Fixtures.engine(VO2Fixtures.history(person)), until: 0)
        let shown = VO2Display.value(empty.state, on: VO2Fixtures.date(day: 0), calendar: VO2Fixtures.calendar, onMedication: false)
        XCTAssertEqual(shown.stage, .startingEstimate, "the body-data estimate on day one, with the rough-guess message")
        let plan = VO2SimWorkoutPlan(
            index: 0, id: "first", day: 1, activity: .walk, route: .hilly, isHard: true, hasStops: false, minutes: 45, seed: 0x7_0002,
            vo2max: 43, economyShift: 0, steadyShare: nil, coasting: false, heartRateEdit: .none
        )
        let walk = VO2SimWorkoutMaker(truth: truth, plan: plan, sensors: VO2SimSensors()).input()
        let after = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [walk]), inputs: [walk]), until: 2)
        XCTAssertEqual(after.records.first?.outcome, .used, "a hard 45-minute hilly walk is usable")
        XCTAssertNotEqual(after.state.logVO2max, empty.state.logVO2max)
        XCTAssertNotEqual(VO2Display.stage(after.state, calendar: VO2Fixtures.calendar), .startingEstimate)
    }

    func testTwelveWeeksWithoutWorkoutsNeverReadsAsSteady() throws {
        let run = try built(VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(), anchors: [VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 44)])), until: 84)
        let statuses = run.checkpoints.flatMap(\.trend).map(\.status)
        XCTAssertFalse(statuses.isEmpty)
        XCTAssertFalse(statuses.contains(.steady))
        XCTAssertTrue(run.trend.allSatisfy { $0.status == .notEnoughRecentWorkouts })
    }

    func testWeightFallingFivePercentRaisesTheNumberButNotTheFitnessTrend() throws {
        let weights = stride(from: -60.0, through: 90, by: 1).map { VO2DatedValue(date: VO2Fixtures.date(day: $0, hour: 7), value: $0 < 20 ? 80 : 76) }
        let person = VO2Fixtures.person(weights: weights)
        let run = try built(VO2Fixtures.engine(VO2Fixtures.history(person, anchors: [VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 44)])), until: 70)
        let first = try XCTUnwrap(run.checkpoints.first)
        XCTAssertEqual(run.state.weightInUse, 76)
        XCTAssertEqual(run.state.logVO2max - first.state.logVO2max, log(80.0 / 76), accuracy: 1e-12, "the number rises")
        let snapshot = try XCTUnwrap(first.state.snapshots.last)
        let trend = VO2TrendComparison(state: run.state, snapshot: snapshot, miss: 1)
        XCTAssertEqual(trend.change, 0, accuracy: 1e-9, "fitness did not change")
        XCTAssertGreaterThan(trend.weightPart ?? 0, 0, "the weight line says where the rise came from")
    }

    func testOneOddWeightReadingLeavesTheEstimateUnchanged() throws {
        let steady = stride(from: -60.0, through: 90, by: 1).map { VO2DatedValue(date: VO2Fixtures.date(day: $0, hour: 7), value: 80) }
        var odd = steady
        odd[70].value = 75
        let anchors = [VO2Fixtures.labTest(id: "lab", day: 0, vo2max: 44)]
        let clean = try built(VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(weights: steady), anchors: anchors)), until: 60)
        let withOdd = try built(VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(weights: odd), anchors: anchors)), until: 60)
        XCTAssertEqual(withOdd.state, clean.state)
        XCTAssertEqual(withOdd.state.weightInUse, 80, "cycling demand reads the weight in use, which did not move")
    }

    func testMedicationYearsAreNeverUsed() {
        var person = VO2Fixtures.person()
        person.medications = [VO2MedicationPeriod(start: VO2Fixtures.date(day: -730), stop: VO2Fixtures.date(day: -1))]
        let walks = [-700.0, -400, -10, 10, 20, 30].map { VO2Fixtures.shortWalk(id: "w\(Int($0))", day: $0) }
        let engine = VO2Fixtures.engine(VO2Fixtures.history(person, inputs: walks), inputs: walks)
        XCTAssertEqual(engine.usableWorkouts().map(\.id), ["w20", "w30"], "two weeks after the stop date are left out too")
        let shown = VO2Display.value(VO2Fixtures.state(), on: VO2Fixtures.date(day: 0), calendar: VO2Fixtures.calendar, onMedication: true)
        XCTAssertEqual(shown.stage, .hiddenForMedication)
    }

    func testTwoWaitingWorkoutsAreBothProcessedOnceAnswered() throws {
        let walks = [VO2Fixtures.shortWalk(id: "a", day: 2), VO2Fixtures.shortWalk(id: "b", day: 4)]
        let person = VO2Fixtures.person()
        let waiting = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: walks, waiting: ["a", "b"]), inputs: walks), until: 10)
        XCTAssertTrue(waiting.records.isEmpty)
        let answered = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: walks), inputs: walks), until: 10)
        XCTAssertEqual(answered.records.map(\.id), ["a", "b"])
    }

    /// Maximum 175, the strap holds 183 for 30 s: the question appears, and
    /// until it is answered the setting and the estimate stay as they were.
    func testPendingQuestionLeavesTheSettingAndEstimateUnchanged() throws {
        var pending = VO2Fixtures.shortWalk(id: "pending", day: 5)
        pending.heartRates = VO2Fixtures.strap(from: 0, to: 200, bpm: 150) + VO2Fixtures.strap(from: 200, to: 230, bpm: 183) + VO2Fixtures.strap(from: 230, to: 360, bpm: 150)
        XCTAssertEqual(VO2MaxHeartRateQuestion.offeredReading(pending.heartRates, maximum: 175), 183)
        let setting = VO2MaxHeartRateSetting(value: 175, source: .typedOrAccepted, setOn: VO2Fixtures.date(day: -1), highestRefused: nil)
        let person = VO2Fixtures.person(maxHeartRate: setting)
        let earlier = VO2Fixtures.shortWalk(id: "earlier", day: 2)
        let waiting = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [earlier, pending], waiting: ["pending"]), inputs: [earlier, pending]), until: 10)
        let without = try built(VO2Fixtures.engine(VO2Fixtures.history(person, inputs: [earlier]), inputs: [earlier]), until: 10)
        XCTAssertEqual(waiting.state, without.state)
        XCTAssertEqual(person.maxHeartRate.value, 175)
    }

    func testReplayFromEveryCheckpointMatchesProcessingInOrder() throws {
        let weights = stride(from: -60.0, through: 90, by: 1).map { VO2DatedValue(date: VO2Fixtures.date(day: $0, hour: 7), value: $0 < 30 ? 80 : 77) }
        let walks = [VO2Fixtures.shortWalk(id: "a", day: 10), VO2Fixtures.shortWalk(id: "b", day: 25)]
        let anchors = [VO2Fixtures.labTest(id: "one", day: 0, vo2max: 44), VO2Fixtures.labTest(id: "two", day: 20, vo2max: 46), VO2Fixtures.labTest(id: "three", day: 45, vo2max: 43)]
        let engine = VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(weights: weights), inputs: walks, anchors: anchors), inputs: walks)
        let run = try built(engine, until: 70)
        XCTAssertGreaterThan(run.checkpoints.count, 5)
        for checkpoint in run.checkpoints {
            let stored = try JSONDecoder().decode(VO2Checkpoint.self, from: JSONEncoder().encode(checkpoint))
            let resumed = engine.resume(from: stored, until: VO2Fixtures.date(day: 70))
            XCTAssertEqual(resumed.state, run.state, "from \(checkpoint.weekStart)")
            XCTAssertEqual(resumed.trend, run.trend)
        }
    }
}

extension VO2SimulationTests {
    /// The app builds history in batches through `advance`, carrying each run
    /// on from the last event it processed. Batches of one workout and of all
    /// of them give the state of one build.
    func testBatchedAdvanceEqualsOneBuild() throws {
        let walks = (0 ..< 6).map { VO2Fixtures.shortWalk(id: "walk\($0)", day: 3 + Double($0) * 4) }
        let lab = VO2Fixtures.labTest(id: "lab", day: 10, vo2max: 46)
        let engine = VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(), inputs: walks, anchors: [lab]), inputs: walks)
        let whole = try built(engine, until: 40)
        var batched = try built(engine, until: 3)
        var after = VO2Fixtures.date(day: 3)
        for walk in walks.dropFirst() {
            batched = engine.advance(batched, after: after, until: walk.start)
            after = walk.start
        }
        batched = engine.advance(batched, after: after, until: VO2Fixtures.date(day: 40))
        assertSameState(whole.state, batched.state)
        XCTAssertEqual(whole.records.map(\.id), batched.records.map(\.id))
        XCTAssertEqual(whole.checkpoints.map(\.weekStart), batched.checkpoints.map(\.weekStart))
    }

    /// The app's replay: the latest checkpoint before a change, then
    /// `advance`, gives the state of a build from the beginning.
    func testReplayFromACheckpointThroughAdvanceEqualsOneBuild() throws {
        let walks = (0 ..< 6).map { VO2Fixtures.shortWalk(id: "walk\($0)", day: 3 + Double($0) * 4) }
        let engine = VO2Fixtures.engine(VO2Fixtures.history(VO2Fixtures.person(), inputs: walks, anchors: [VO2Fixtures.labTest(id: "lab", day: 1, vo2max: 44)]), inputs: walks)
        let whole = try built(engine, until: 40)
        let checkpoint = try XCTUnwrap(whole.checkpoints.first { $0.weekStart > VO2Fixtures.date(day: 8) })
        let earlier = whole.records.filter { $0.date <= checkpoint.weekStart }
        let start = VO2Run(state: checkpoint.state, checkpoints: [checkpoint], records: earlier, trend: checkpoint.trend)
        let replayed = engine.advance(start, after: checkpoint.weekStart, until: VO2Fixtures.date(day: 40))
        assertSameState(whole.state, replayed.state)
        XCTAssertEqual(whole.records.map(\.id), replayed.records.map(\.id))
    }
}
