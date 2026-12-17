@testable import Emuqu
import XCTest

/// What the detail view and a workout's summary show of how the estimate got
/// to its number, built from the stored estimate alone; the older stored
/// format read as the current one; and the card's status after setup.
@MainActor
final class VO2ExplanationTests: XCTestCase {
    private static let plainSeal = JSONFileSeal(seal: { $0 }, open: { $0 })
    private static let weekStart = Date(timeIntervalSince1970: 1_700_000_000)

    private var calendar: Calendar { VO2MaxCoordinator.engineCalendar }

    private func state(_ vo2max: Double, on date: Date = weekStart) -> VO2State {
        let belief = VO2StartingBelief.belief(logVO2max: log(vo2max), logSD: 0.17, maxHeartRateSD: 10, maxHeartRate: 180, restingHeartRate: 60)
        return VO2State(belief: belief, date: date, weightInUse: 75)
    }

    private func person(setup: VO2SetupAnswers = VO2SetupAnswers()) -> VO2Person {
        VO2Person(
            birthday: Date(timeIntervalSince1970: 0), isFemale: true, setup: setup, setupDate: Self.weekStart,
            maxHeartRate: VO2MaxHeartRateSetting(value: 180, source: .typedOrAccepted, setOn: nil, highestRefused: nil), medications: [],
            weights: [VO2DatedValue(date: Date(timeIntervalSince1970: 1_699_900_000), value: 70)],
            appleResting: [VO2DatedValue(date: Date(timeIntervalSince1970: 1_699_900_000), value: 58)], overnightLows: []
        )
    }

    private func entry(_ session: UUID, at seconds: TimeInterval, sport: Sport?, source: VO2WorkoutSource? = nil) -> VO2CatalogEntry {
        let start = Date(timeIntervalSince1970: seconds)
        let summary = VO2WorkoutSummary(id: session.uuidString, start: start, end: start.addingTimeInterval(3600), profile: .native, validHeartRateBlocks: 100)
        return VO2CatalogEntry(summary: summary, source: source ?? .archive(session), fingerprint: "f", sport: sport)
    }

    private func estimate(records: [VO2WorkoutRecord], catalog: [VO2CatalogEntry]) -> VO2StoredEstimate {
        let checkpoint = VO2Checkpoint(weekStart: Self.weekStart, state: state(42), trend: [])
        return VO2StoredEstimate(
            state: state(44, on: Self.weekStart.addingTimeInterval(7 * 86_400)), checkpoints: [checkpoint], records: records, trend: [],
            processedThrough: Self.weekStart, person: person(), anchors: [], waitingWorkoutIDs: [], catalog: catalog, nightLows: [:]
        )
    }

    func testRowsAreNewestFirstWithEachWorkoutsChangeFromTheOneBefore() throws {
        let walk = UUID()
        let hike = UUID()
        let imported = UUID()
        let catalog = [
            entry(walk, at: 1_700_100_000, sport: .walk),
            entry(hike, at: 1_700_200_000, sport: .hike),
            entry(imported, at: 1_700_300_000, sport: .run, source: .health(imported))
        ]
        let indoor = VO2MaxCoordinator.unusable(.archive(UUID()), start: Date(timeIntervalSince1970: 1_700_400_000), fingerprint: "g", reason: .indoor)
        let records = [
            VO2WorkoutRecord(id: hike.uuidString, date: Date(timeIntervalSince1970: 1_700_200_000), outcome: .doesNotMatch, usefulMinutes: 0, vo2maxAfter: 43.5),
            VO2WorkoutRecord(id: walk.uuidString, date: Date(timeIntervalSince1970: 1_700_100_000), outcome: .used, usefulMinutes: 22.4, vo2maxAfter: 43),
            VO2WorkoutRecord(id: imported.uuidString, date: Date(timeIntervalSince1970: 1_700_300_000), outcome: .used, usefulMinutes: 30, vo2maxAfter: 44)
        ]
        let rows = VO2MaxCoordinator.rows(estimate(records: records, catalog: catalog + [indoor]), startValue: 41)

        XCTAssertEqual(rows.map(\.date), rows.map(\.date).sorted(by: >), "newest first")
        XCTAssertEqual(rows.first?.outcome, .notUsed(.indoor))
        XCTAssertNil(rows.first?.vo2maxAfter, "a workout left out before the engine has no estimate after it")
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let first = try XCTUnwrap(byID[walk.uuidString])
        XCTAssertEqual(try XCTUnwrap(first.change), 2, accuracy: 1e-9, "the first workout is measured from the start")
        XCTAssertEqual(first.sport, .walk)
        XCTAssertEqual(first.sessionID, walk)
        XCTAssertEqual(try XCTUnwrap(byID[hike.uuidString]?.change), 0, accuracy: 1e-9, "a workout not used moves nothing")
        let fromHealth = try XCTUnwrap(byID[imported.uuidString])
        XCTAssertEqual(try XCTUnwrap(fromHealth.change), 0.5, accuracy: 1e-9)
        XCTAssertNil(fromHealth.sessionID, "an Apple Health workout has no summary in the app")
    }

    func testTheFirstWorkoutHasNoChangeWithoutAStart() {
        let walk = UUID()
        let record = VO2WorkoutRecord(id: walk.uuidString, date: Date(timeIntervalSince1970: 1_700_100_000), outcome: .used, usefulMinutes: 20, vo2maxAfter: 43)
        let rows = VO2MaxCoordinator.rows(estimate(records: [record], catalog: [entry(walk, at: 1_700_100_000, sport: .walk)]), startValue: nil)
        XCTAssertNil(rows.first?.change)
        XCTAssertEqual(rows.first.flatMap(VO2MaxCopy.movement), VO2MaxCopy.movement(VO2WorkoutRow(
            id: "x", date: .now, sport: nil, outcome: .used, usefulMinutes: 20, vo2maxAfter: 43, change: nil, sessionID: nil
        )))
    }

    /// A rejected workout after setup answers moved the estimate shows no
    /// change of its own: its change is measured from the estimate just
    /// before it, not from the previous workout.
    func testAWorkoutShowsOnlyItsOwnChange() throws {
        let earlier = UUID(), rejected = UUID()
        let records = [
            VO2WorkoutRecord(id: earlier.uuidString, date: Date(timeIntervalSince1970: 1_700_100_000), outcome: .used, usefulMinutes: 20, vo2maxAfter: 32.4, vo2maxBefore: 32.6),
            VO2WorkoutRecord(id: rejected.uuidString, date: Date(timeIntervalSince1970: 1_700_200_000), outcome: .doesNotMatch, usefulMinutes: 8, vo2maxAfter: 43.4, vo2maxBefore: 43.4)
        ]
        let catalog = [entry(earlier, at: 1_700_100_000, sport: .walk), entry(rejected, at: 1_700_200_000, sport: .walk)]
        let rows = Dictionary(uniqueKeysWithValues: VO2MaxCoordinator.rows(estimate(records: records, catalog: catalog), startValue: 30).map { ($0.id, $0) })
        XCTAssertEqual(try XCTUnwrap(rows[rejected.uuidString]?.change), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(rows[earlier.uuidString]?.change), -0.2, accuracy: 1e-9)
    }

    /// A record stored before the value just before it was kept: a workout
    /// not used shows no change, whatever happened since the last one.
    func testAnOlderRejectedRecordShowsNoChange() throws {
        let rejected = UUID()
        let record = VO2WorkoutRecord(id: rejected.uuidString, date: Date(timeIntervalSince1970: 1_700_200_000), outcome: .doesNotMatch, usefulMinutes: 8, vo2maxAfter: 43.4)
        let rows = VO2MaxCoordinator.rows(estimate(records: [record], catalog: [entry(rejected, at: 1_700_200_000, sport: .walk)]), startValue: 32.4)
        XCTAssertEqual(try XCTUnwrap(rows.first?.change), 0, accuracy: 1e-9)
    }

    func testHistoryIsEachCheckpointByTheDisplayRuleThenToday() throws {
        let saved = estimate(records: [], catalog: [])
        let now = Self.weekStart.addingTimeInterval(10 * 86_400)
        let history = VO2MaxCoordinator.explanation(saved, start: nil, now: now, calendar: calendar).history
        XCTAssertEqual(history.count, 2)
        let shown = VO2Display.value(saved.checkpoints[0].state, on: Self.weekStart, calendar: calendar, onMedication: false)
        XCTAssertEqual(history[0].vo2max, shown.vo2max, accuracy: 1e-9)
        XCTAssertEqual(history[0].lower, shown.lower, accuracy: 1e-9)
        XCTAssertEqual(history[0].upper, shown.upper, accuracy: 1e-9)
        XCTAssertEqual(history[1].date, now)
    }

    func testTheStartComesFromTheEngineWithItsBasis() throws {
        let history = VO2History(person: person(), workouts: [], anchors: [], waitingWorkoutIDs: [])
        let engine = VO2Engine(history: history, calendar: calendar) { _ in nil }
        let start = try XCTUnwrap(engine.startSummary())
        let builder = VO2Start(person: person(), calendar: calendar)
        guard case let .success(built) = builder.state(on: Self.weekStart, hasHistoryBeforeSetup: false) else { return XCTFail("the start should build") }
        XCTAssertEqual(start.vo2max, exp(built.logVO2max), accuracy: 1e-9)
        XCTAssertEqual(start.basis, .bodyData)
        XCTAssertEqual(start.weightKg, 70)
        XCTAssertTrue(start.isFemale)
        XCTAssertNil(start.test)
    }

    func testALabTestOnTheFirstDayIsNamedWithTheValueItSet() throws {
        let lab = VO2Anchor(id: "lab", date: Self.weekStart, kind: .labTreadmill(vo2max: 46), altitudeMeters: nil)
        let history = VO2History(person: person(), workouts: [], anchors: [lab], waitingWorkoutIDs: [])
        let start = try XCTUnwrap(VO2Engine(history: history, calendar: calendar) { _ in nil }.startSummary())
        XCTAssertEqual(start.test?.id, "lab")
        let after = try XCTUnwrap(start.afterTest)
        XCTAssertGreaterThan(after, start.vo2max, "a lab value above the body-data start pulls it up")
    }

    func testAFormatTwoFileReadsAsTheCurrentFormat() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = VO2EstimateStore(directory: directory, seal: Self.plainSeal)
        var old = estimate(records: [], catalog: [entry(UUID(), at: 1_700_100_000, sport: nil)])
        old.format = 2
        try store.save(old, generation: store.generation)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.format, VO2StoredEstimate.currentFormat)
        XCTAssertNil(loaded.catalog.first?.sport)
        XCTAssertTrue(VO2MaxCoordinator.needsSport(try XCTUnwrap(loaded.catalog.first)), "read once more for its sport")
        var unknown = old
        unknown.format = VO2StoredEstimate.currentFormat + 1
        try store.save(unknown, generation: store.generation)
        XCTAssertNil(store.load())
    }

    func testAnIndoorWorkoutIsNotReadAgainForItsSport() {
        let indoor = VO2MaxCoordinator.unusable(.archive(UUID()), start: Self.weekStart, fingerprint: "f", reason: .indoor)
        XCTAssertFalse(VO2MaxCoordinator.needsSport(indoor))
    }

    func testOnlyANumberOrTheMedicationNoticeStaysWhileAComputeRuns() {
        XCTAssertFalse(VO2CoordinatorStatus.needsSetup([]).showsEstimate, "setup done goes to Working out, not Start")
        XCTAssertFalse(VO2CoordinatorStatus.healthUnavailable.showsEstimate)
        XCTAssertFalse(VO2CoordinatorStatus.checkValue(.weight).showsEstimate)
        XCTAssertTrue(VO2CoordinatorStatus.hiddenForMedication.showsEstimate)
    }

    func testHillFactorInPlainWords() {
        XCTAssertNotEqual(VO2MaxCopy.hillFactor(1.12), VO2MaxCopy.hillFactor(0.88))
        XCTAssertEqual(VO2MaxCopy.hillFactor(1.004), VO2MaxCopy.hillFactor(0.996), "under half a percent either way reads as the same")
    }
}
