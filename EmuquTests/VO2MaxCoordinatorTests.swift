@testable import Emuqu
import XCTest

/// The coordinator's pure parts: the estimate's settings, its own file and
/// its write gate, the replay plan of section 11, batching, the overnight HRV
/// flag and the start check.
final class VO2MaxCoordinatorTests: XCTestCase {
    private static let plainSeal = JSONFileSeal(seal: { $0 }, open: { $0 })
    private static let processed = Date(timeIntervalSince1970: 1_702_000_000)

    private func temporaryStore() throws -> VO2EstimateStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return VO2EstimateStore(directory: directory, seal: Self.plainSeal)
    }

    private func sampleState() -> VO2State {
        let belief = VO2StartingBelief.belief(logVO2max: log(42), logSD: 0.17, maxHeartRateSD: 10, maxHeartRate: 180, restingHeartRate: 60)
        return VO2State(belief: belief, date: Date(timeIntervalSince1970: 1_700_000_000), weightInUse: 75)
    }

    private func person(weights: [VO2DatedValue] = []) -> VO2Person {
        VO2Person(
            birthday: Date(timeIntervalSince1970: 0), isFemale: false, setup: VO2SetupAnswers(), setupDate: Date(timeIntervalSince1970: 1_700_000_000),
            maxHeartRate: VO2MaxHeartRateSetting(value: 180, source: .typedOrAccepted, setOn: nil, highestRefused: nil),
            medications: [], weights: weights, appleResting: [VO2DatedValue(date: Date(timeIntervalSince1970: 1_600_000_000), value: 58)], overnightLows: []
        )
    }

    private func gathered(catalog: [VO2CatalogEntry], weights: [VO2DatedValue] = []) -> VO2Gathered {
        VO2Gathered(
            person: person(weights: weights), anchors: [], catalog: catalog, waitingWorkoutIDs: [], nightlyLnRMSSD: [], nightLows: [:], startProblem: nil
        )
    }

    private func stored(_ gathered: VO2Gathered) -> VO2StoredEstimate {
        let state = sampleState()
        let checkpoint = VO2Checkpoint(weekStart: Date(timeIntervalSince1970: 1_700_000_000), state: state, trend: [])
        return VO2StoredEstimate(
            state: state, checkpoints: [checkpoint], records: [], trend: [], processedThrough: Self.processed,
            person: gathered.person, anchors: gathered.anchors, waitingWorkoutIDs: [], catalog: gathered.catalog, nightLows: [:]
        )
    }

    private func entry(_ id: String, at seconds: TimeInterval, fingerprint: String) -> VO2CatalogEntry {
        let start = Date(timeIntervalSince1970: seconds)
        let summary = VO2WorkoutSummary(id: id, start: start, end: start.addingTimeInterval(3600), profile: .native, validHeartRateBlocks: 100)
        return VO2CatalogEntry(summary: summary, source: .archive(UUID()), fingerprint: fingerprint)
    }

    func testSettingsWithMissingKeysDecodeToDefaults() throws {
        let decoded = try JSONDecoder().decode(VO2MaxEstimateSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, VO2MaxEstimateSettings())
    }

    func testSettingsRoundTrip() throws {
        var settings = VO2MaxEstimateSettings()
        settings.medicationAnswered = true
        settings.medications = [VO2MedicationPeriod(start: Date(timeIntervalSince1970: 1_000), stop: nil)]
        settings.anchors = [VO2Anchor(id: "a", date: Date(timeIntervalSince1970: 2_000), kind: .rampTest(watts: 250), altitudeMeters: nil)]
        settings.highestRefusedReading = 183
        settings.typedWeights = [
            VO2SettingsWeight(date: .distantPast, value: 80, filledFromAppleHealth: false),
            VO2SettingsWeight(date: Date(timeIntervalSince1970: 3_000), value: 78, filledFromAppleHealth: true)
        ]
        let decoded = try JSONDecoder().decode(VO2MaxEstimateSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    /// Each Settings weight is dated with whether Settings filled it from
    /// Apple Health; one dated before that was recorded reads as maybe Apple
    /// Health's.
    func testSettingsWeightsAreDatedWithWhereTheyCameFrom() throws {
        var estimate = VO2MaxEstimateSettings()
        VO2MaxCoordinator.dateTypedWeight(80, filledFromAppleHealth: true, in: &estimate, now: Date(timeIntervalSince1970: 1_000))
        VO2MaxCoordinator.dateTypedWeight(78, filledFromAppleHealth: false, in: &estimate, now: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(estimate.typedWeights.map(\.filledFromAppleHealth), [true, false])
        XCTAssertEqual(estimate.typedWeights.first?.date, .distantPast)
        let older = try JSONDecoder().decode(
            VO2MaxEstimateSettings.self, from: Data(#"{"typedWeights":[{"date":0,"value":80}]}"#.utf8)
        )
        XCTAssertEqual(older.typedWeights.map(\.mayBeFromAppleHealth), [true])
    }

    /// A weight saved before its source was kept is marked Apple Health's
    /// when a reading there matches it, typed when none does, and left
    /// unmarked while Apple Health holds no reading at all.
    func testWeightsSavedWithoutTheirSourceAreMarkedAgainstAppleHealth() {
        let weights = [
            VO2SettingsWeight(date: .distantPast, value: 81.6, filledFromAppleHealth: nil),
            VO2SettingsWeight(date: Date(timeIntervalSince1970: 1_000), value: 79, filledFromAppleHealth: nil),
            VO2SettingsWeight(date: Date(timeIntervalSince1970: 2_000), value: 78, filledFromAppleHealth: true)
        ]
        let readings = [VO2DatedValue(date: Date(timeIntervalSince1970: 500), value: 81.62)]
        let marked = VO2MaxCoordinator.markingSource(of: weights, against: readings)
        XCTAssertEqual(marked.map(\.filledFromAppleHealth), [true, false, true])
        XCTAssertEqual(VO2MaxCoordinator.markingSource(of: weights, against: []), weights)
    }

    func testStoreRoundTripsAndKeepsTheLogWhenTheEstimateIsDeleted() throws {
        let store = try temporaryStore()
        let estimate = stored(gathered(catalog: []))
        let generation = store.generation
        try store.save(estimate, generation: generation)
        XCTAssertEqual(store.load(), estimate)
        let display = VO2Display.value(estimate.state, on: estimate.state.date, calendar: Calendar(identifier: .gregorian), onMedication: false)
        let entry = VO2DailyLogEntry(day: estimate.state.date, value: display)
        try store.appendToLog(entry, calendar: Calendar(identifier: .gregorian), generation: generation)
        try store.appendToLog(entry, calendar: Calendar(identifier: .gregorian), generation: generation)
        try store.deleteEstimate()
        XCTAssertNil(store.load())
        XCTAssertEqual(store.loadLog().count, 1)
    }

    /// An estimate saved under another parameter set does not load, and the
    /// compute reads as a rebuild from the last logged day, not a first
    /// launch.
    func testAnEstimateUnderAnotherParameterSetIsARebuildNotAFirstLaunch() throws {
        let store = try temporaryStore()
        XCTAssertEqual(VO2EstimateRead(stored: store.load(), store: store), .firstLaunch)
        var old = stored(gathered(catalog: []))
        old.parameterSet = "an-earlier-set"
        try store.save(old, generation: store.generation)
        XCTAssertNil(store.load())
        XCTAssertEqual(VO2EstimateRead(stored: store.load(), store: store), .rebuild(lastLoggedDay: nil))
        let day = Date(timeIntervalSince1970: 1_765_000_000)
        let display = VO2Display.value(old.state, on: old.state.date, calendar: Calendar(identifier: .gregorian), onMedication: false)
        try store.appendToLog(VO2DailyLogEntry(day: day, value: display), calendar: Calendar(identifier: .gregorian), generation: store.generation)
        let logged = try XCTUnwrap(store.loadLog().last?.day)
        XCTAssertEqual(VO2EstimateRead(stored: store.load(), store: store), .rebuild(lastLoggedDay: logged))
        try store.save(stored(gathered(catalog: [])), generation: store.generation)
        XCTAssertEqual(VO2EstimateRead(stored: store.load(), store: store), .continuing)
    }

    /// Section 9.4: a rebuild asks only about workouts from the last logged
    /// day on, even after the first-launch question was asked, so a reading
    /// offered before the rebuild is not offered again.
    func testARebuildAsksOnlyAboutWorkoutsFromTheLastLoggedDay() {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let lastLogged = now.addingTimeInterval(-3 * 86_400)
        let older = VO2ReadWorkout(entry: entry("older", at: lastLogged.timeIntervalSince1970 - 86_400, fingerprint: "a|"), offeredReading: 196)
        let newer = VO2ReadWorkout(entry: entry("newer", at: lastLogged.timeIntervalSince1970 + 3_600, fingerprint: "b|"), offeredReading: 194)
        let asking = VO2MaxCoordinator.askingWorkouts(
            [older, newer], read: .rebuild(lastLoggedDay: lastLogged), highestRefused: nil, askedOnFirstLaunch: true, now: now
        )
        XCTAssertEqual(asking.map(\.entry.summary.id), ["newer"])
    }

    /// A first launch asks once, about the last 12 months; continuing asks
    /// about any workout above the highest refused reading.
    func testAFirstLaunchAsksOnceAndContinuingAsksAboveTheRefusedReading() {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let recent = VO2ReadWorkout(entry: entry("recent", at: now.timeIntervalSince1970 - 30 * 86_400, fingerprint: "a|"), offeredReading: 196)
        let old = VO2ReadWorkout(entry: entry("old", at: now.timeIntervalSince1970 - 400 * 86_400, fingerprint: "b|"), offeredReading: 199)
        let refusedBelow = VO2ReadWorkout(entry: entry("refused", at: now.timeIntervalSince1970 - 10 * 86_400, fingerprint: "c|"), offeredReading: 190)
        let all = [recent, old, refusedBelow]
        let firstAsk = VO2MaxCoordinator.askingWorkouts(all, read: .firstLaunch, highestRefused: 192, askedOnFirstLaunch: false, now: now)
        XCTAssertEqual(firstAsk.map(\.entry.summary.id), ["recent"])
        XCTAssertTrue(VO2MaxCoordinator.askingWorkouts(all, read: .firstLaunch, highestRefused: 192, askedOnFirstLaunch: true, now: now).isEmpty)
        let continuing = VO2MaxCoordinator.askingWorkouts(all, read: .continuing, highestRefused: 192, askedOnFirstLaunch: true, now: now)
        XCTAssertEqual(continuing.map(\.entry.summary.id), ["recent", "old"])
    }

    /// A compute that started before "Delete All My Data" can never write
    /// the files back.
    func testAWriteFromBeforeDeleteAllIsRefused() throws {
        let store = try temporaryStore()
        let estimate = stored(gathered(catalog: []))
        let before = store.generation
        try store.deleteAll()
        XCTAssertFalse(try store.save(estimate, generation: before))
        XCTAssertNil(store.load())
        XCTAssertTrue(try store.save(estimate, generation: store.generation))
    }

    func testPlanRebuildsWhenTheStartChanged() {
        let saved = stored(gathered(catalog: []))
        var changed = gathered(catalog: [])
        changed.person.maxHeartRate.value = 185
        guard case .rebuild = VO2MaxCoordinator.plan(stored: saved, gathered: changed) else { return XCTFail("expected a rebuild") }
    }

    func testPlanCarriesOnWhenOnlyNewerWorkoutsArrived() {
        let old = entry("old", at: 1_701_000_000, fingerprint: "a")
        let saved = stored(gathered(catalog: [old]))
        let now = gathered(catalog: [old, entry("new", at: 1_703_000_000, fingerprint: "b")])
        guard case let .carryOn(_, after) = VO2MaxCoordinator.plan(stored: saved, gathered: now) else { return XCTFail("expected to carry on") }
        XCTAssertEqual(after, Self.processed)
    }

    func testPlanReplaysFromTheCheckpointBeforeAnEditedWorkout() {
        let saved = stored(gathered(catalog: [entry("old", at: 1_701_000_000, fingerprint: "a")]))
        let now = gathered(catalog: [entry("old", at: 1_701_000_000, fingerprint: "a2")])
        guard case let .carryOn(_, after) = VO2MaxCoordinator.plan(stored: saved, gathered: now) else { return XCTFail("expected a replay") }
        XCTAssertEqual(after, Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// A workout found unusable again on a later day is the workout it was:
    /// the day it was read on is not part of what a change is compared by,
    /// so the run carries on rather than replaying from it (section 11).
    func testARecheckThatFindsTheSameWorkoutStartsNoReplay() {
        let source = VO2WorkoutSource.health(UUID())
        let start = Date(timeIntervalSince1970: 1_701_000_000)
        let yesterday = VO2MaxCoordinator.unusable(source, start: start, fingerprint: "e", reason: .noAltitude, checkedDay: 20_000)
        let today = VO2MaxCoordinator.unusable(source, start: start, fingerprint: "e", reason: .noAltitude, checkedDay: 20_001)
        let saved = stored(gathered(catalog: [yesterday]))
        guard case let .carryOn(_, after) = VO2MaxCoordinator.plan(stored: saved, gathered: gathered(catalog: [today])) else {
            return XCTFail("expected to carry on")
        }
        XCTAssertEqual(after, Self.processed)
        XCTAssertFalse(yesterday.isCurrent(on: 20_001), "read again on a later day")
        XCTAssertTrue(today.isCurrent(on: 20_001))
    }

    /// Formats 2 and 3 kept the day inside the fingerprint; loading splits
    /// it out, so the first refresh after the update finds every workout
    /// as it was. A fingerprint without a day is left alone.
    func testAnOlderFileSplitsTheDayOutOfEachFingerprint() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_701_000_000)
        let health = VO2MaxCoordinator.unusable(.health(UUID()), start: start, fingerprint: "787654321.5|20000", reason: .noAltitude)
        let waiting = entry("waiting", at: 1_701_000_000, fingerprint: "hash|WATCH|20000")
        let read = entry("read", at: 1_701_000_000, fingerprint: "hash|")
        var old = stored(gathered(catalog: [health, waiting, read]))
        old.format = 3
        try store.save(old, generation: store.generation)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.catalog.map(\.fingerprint), ["787654321.5", "hash|WATCH", "hash|"])
        // App workouts also come back due for reading (format 7).
        XCTAssertEqual(loaded.catalog.map(\.checkedDay), [20_000, 0, 0])
    }

    /// Before format 7 an app workout did not keep where its heights came
    /// from; loading keeps every entry but makes each app workout due for
    /// reading, so a read that finds it as it was starts no replay.
    func testAFormatSixFileReadsEveryAppWorkoutAgain() throws {
        let store = try temporaryStore()
        let app = entry("app", at: 1_701_000_000, fingerprint: "hash|")
        let health = VO2MaxCoordinator.unusable(.health(UUID()), start: Date(timeIntervalSince1970: 1_701_000_000), fingerprint: "1.5", reason: .noAltitude)
        var old = stored(gathered(catalog: [app, health]))
        old.format = 6
        try store.save(old, generation: store.generation)
        let loaded = try XCTUnwrap(store.load())
        let today = VO2CatalogEntry.dayNumber(Date())
        XCTAssertEqual(loaded.catalog.map { $0.isCurrent(on: today) }, [false, true])
        XCTAssertEqual(loaded.catalog.map(\.changeKey), [app.changeKey, health.changeKey])
    }

    /// Section 18.3: a stored GPS track read against an older height map is
    /// read again; a barometer workout is not.
    func testAStoredTrackIsReadAgainWhenTheHeightMapGrows() {
        var track = entry("track", at: 1_701_000_000, fingerprint: "a|")
        track.heightSource = .storedTrack(mapKey: "3", digest: nil)
        var barometer = entry("barometer", at: 1_701_000_000, fingerprint: "b|")
        barometer.heightSource = .barometer
        XCTAssertTrue(VO2MaxCoordinator.stands(track, fingerprint: "a|", on: 20_000, mapKey: "3"))
        XCTAssertFalse(VO2MaxCoordinator.stands(track, fingerprint: "a|", on: 20_000, mapKey: "5"))
        XCTAssertTrue(VO2MaxCoordinator.stands(barometer, fingerprint: "b|", on: 20_000, mapKey: "5"))
    }

    /// A track read again with the same heights starts no replay; new
    /// heights replay from it (section 11).
    func testOnlyChangedHeightsReplay() {
        var before = entry("track", at: 1_701_000_000, fingerprint: "a|")
        before.heightSource = .storedTrack(mapKey: "3", digest: "d1")
        var same = before
        same.heightSource = .storedTrack(mapKey: "5", digest: "d1")
        var changed = before
        changed.heightSource = .storedTrack(mapKey: "5", digest: "d2")
        let saved = stored(gathered(catalog: [before]))
        guard case let .carryOn(_, carried) = VO2MaxCoordinator.plan(stored: saved, gathered: gathered(catalog: [same])) else { return XCTFail("expected to carry on") }
        XCTAssertEqual(carried, Self.processed)
        guard case let .carryOn(_, replayed) = VO2MaxCoordinator.plan(stored: saved, gathered: gathered(catalog: [changed])) else { return XCTFail("expected a replay") }
        XCTAssertEqual(replayed, Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// Before format 6 an app workout with no stored fix times was left out;
    /// loading drops those entries, and app workouts left out for altitude,
    /// so they are read again with their fixes placed on the samples. An
    /// Apple Health workout left out for altitude stays as it was.
    func testAFormatFiveFileReadsLeftOutAppTracksAgain() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_701_000_000)
        let untimed = VO2MaxCoordinator.unusable(.archive(UUID()), start: start, fingerprint: "a|", reason: .noTimedTrack)
        let noAltitude = VO2MaxCoordinator.unusable(.archive(UUID()), start: start, fingerprint: "b|", reason: .noAltitude)
        let indoor = VO2MaxCoordinator.unusable(.archive(UUID()), start: start, fingerprint: "c|", reason: .indoor)
        let health = VO2MaxCoordinator.unusable(.health(UUID()), start: start, fingerprint: "1.5", reason: .noAltitude, checkedDay: 20_000)
        var old = stored(gathered(catalog: [untimed, noAltitude, indoor, health]))
        old.format = 5
        try store.save(old, generation: store.generation)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.catalog.map(\.fingerprint), ["c|", "1.5"])
    }

    /// A reading that arrives late for a processed day replays from the
    /// checkpoint before it, not from the beginning.
    func testALateWeightReadingReplaysFromItsWeek() {
        let saved = stored(gathered(catalog: []))
        let now = gathered(catalog: [], weights: [VO2DatedValue(date: Date(timeIntervalSince1970: 1_701_500_000), value: 74)])
        guard case let .carryOn(_, after) = VO2MaxCoordinator.plan(stored: saved, gathered: now) else { return XCTFail("expected a replay") }
        XCTAssertEqual(after, Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testBatchesNeverSplitWorkoutsThatStartTogether() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workouts = (0 ..< 51).map { VO2WorkoutSummary(id: "w\($0)", start: start.addingTimeInterval(Double(min($0, 49)) * 3600), end: start, profile: .native, validHeartRateBlocks: 1) }
        let batches = VO2MaxCoordinator.batches(workouts)
        XCTAssertEqual(batches.count, 1, "the 50th and 51st start together, so they stay in one batch")
        XCTAssertEqual(VO2MaxCoordinator.batches(workouts + [VO2WorkoutSummary(id: "late", start: start.addingTimeInterval(1e6), end: start, profile: .native, validHeartRateBlocks: 1)]).count, 2)
    }

    func testOvernightHRVIsLowOnlyMoreThanOneSDBelowItsMean() {
        let day = 86_400.0
        let base = (0 ..< 20).map { VO2DatedValue(date: Date(timeIntervalSince1970: Double($0) * day), value: $0.isMultiple(of: 2) ? 4.0 : 4.2) }
        let low = base + [VO2DatedValue(date: Date(timeIntervalSince1970: 20 * day), value: 3.5)]
        XCTAssertTrue(VO2OvernightHRV.isLow(on: Date(timeIntervalSince1970: 20 * day + 3600), nights: low))
        let normal = base + [VO2DatedValue(date: Date(timeIntervalSince1970: 20 * day), value: 4.1)]
        XCTAssertFalse(VO2OvernightHRV.isLow(on: Date(timeIntervalSince1970: 20 * day + 3600), nights: normal))
    }

    func testTheStartCheckNamesTheMissingValue() {
        let now = Date(timeIntervalSince1970: 1_702_000_000)
        let calendar = VO2MaxCoordinator.engineCalendar
        XCTAssertEqual(VO2StartCheck.missing(person(), anchors: [], on: now, calendar: calendar), .weight)
        var weighed = person(weights: [VO2DatedValue(date: .distantPast, value: 75)])
        XCTAssertNil(VO2StartCheck.missing(weighed, anchors: [], on: now, calendar: calendar))
        weighed.appleResting = []
        XCTAssertEqual(VO2StartCheck.missing(weighed, anchors: [], on: now, calendar: calendar), .restingHeartRate)
        let lab = VO2Anchor(id: "lab", date: now, kind: .labTreadmill(vo2max: 45), altitudeMeters: nil)
        XCTAssertNil(VO2StartCheck.missing(weighed, anchors: [lab], on: now, calendar: calendar), "a treadmill lab test needs no resting heart rate")
    }

    func testTheLastWorkoutCanBeOneThatWasNotUsed() {
        let saved = stored(gathered(catalog: []))
        let indoor = VO2MaxCoordinator.unusable(.archive(UUID()), start: Date(timeIntervalSince1970: 1_701_900_000), fingerprint: "f", reason: .indoor)
        XCTAssertEqual(VO2MaxCoordinator.lastWorkout(saved, catalog: [indoor])?.outcome, .notUsed(.indoor))
    }

    func testWaistOutsideItsRangeIsNotAnsweredAndASavedWaistReadsBack() {
        XCTAssertNil(VO2SetupAnswers.waist(from: "20"))
        XCTAssertEqual(VO2SetupAnswers.waist(from: VO2SetupAnswers.waistText(85.5)), 85.5)
    }

    func testMedicationDatesAreWholeDaysAndStoppingKeepsThePeriod() {
        let calendar = VO2MaxCoordinator.engineCalendar
        let period = VO2MedicationPeriod.starting(on: Date(timeIntervalSince1970: 1_700_050_000), calendar: calendar)
        XCTAssertEqual(period.start, calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_050_000)))
        let stopped = period.ongoing(false, today: Date(timeIntervalSince1970: 1_701_000_000), calendar: calendar)
        XCTAssertEqual(stopped.start, period.start)
        XCTAssertNotNil(stopped.stop)
    }
}
