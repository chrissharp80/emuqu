import CoreLocation
@testable import Emuqu
import XCTest

/// What a saved workout gives a provider that may train on its input
/// (`HealthDataShaping.session`, `.withoutAppleHealth`): no row's distance or
/// pace the iPhone pedometer measured (`WorkoutMetadata.pedometerOffsets`),
/// no zone time, max heart rate or energy worked out from a profile value
/// Apple Health filled in (`HealthDataShaping.withProfileFigures`), and no
/// saved route read from Apple Health (`SavedRoute.routeFromAppleHealth`).
/// Also the iCloud restore of a route Apple Health supplied, which follows a
/// trim made on another device (`HRVSession.spansSameTime`).
@MainActor
final class StoredWorkoutSharingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    /// A pace no GPS row carries, on each row the pedometer measured.
    private static let pedometerPace = 1_111.0
    private static let gpsPace = 600.0

    // MARK: - Pedometer rows of a saved workout

    /// In a GPS-led walk only the rows the pedometer measured lose their
    /// distance and pace; the GPS rows and the GPS distance stay.
    func testOnlyThePedometersRowsLoseTheirDistanceAndPace() throws {
        let shaped = try XCTUnwrap(HealthDataShaping.session(makeWalk(pedometerOffsets: [1]), sharing: .withoutAppleHealth))
        let rows = try XCTUnwrap(shaped.workoutMetadata?.samples)
        XCTAssertNil(rows[1].distanceMeters)
        XCTAssertNil(rows[1].paceSecPerKm)
        XCTAssertEqual(rows[0].paceSecPerKm, Self.gpsPace)
        XCTAssertEqual(rows[2].paceSecPerKm, Self.gpsPace)
        XCTAssertEqual(shaped.workoutMetadata?.distanceMeters, 3_200)
        XCTAssertFalse(rows.contains { $0.paceSecPerKm == Self.pedometerPace })
    }

    func testAProviderThatDoesNotTrainKeepsThePedometersRows() throws {
        let walk = makeWalk(pedometerOffsets: [1])
        let shaped = try XCTUnwrap(HealthDataShaping.session(walk, sharing: .allData))
        XCTAssertEqual(shaped.workoutMetadata?.samples?[1].paceSecPerKm, Self.pedometerPace)
    }

    /// A workout saved before its rows were marked, in a sport the pedometer
    /// counts, has every row read as the pedometer's (fail closed, as an
    /// unrecorded live snapshot is); a ride or a row keeps its rows.
    func testRowsSavedBeforeTheyWereMarkedAreReadAsThePedometers() throws {
        let walk = try XCTUnwrap(HealthDataShaping.session(makeWalk(pedometerOffsets: nil), sharing: .withoutAppleHealth))
        XCTAssertTrue(walk.workoutMetadata?.samples?.allSatisfy { $0.paceSecPerKm == nil } == true)
        XCTAssertEqual(walk.workoutMetadata?.distanceMeters, 3_200, "the GPS distance is the GPS's")

        let ride = try XCTUnwrap(HealthDataShaping.session(makeWalk(pedometerOffsets: nil, sport: .bike), sharing: .withoutAppleHealth))
        XCTAssertEqual(ride.workoutMetadata?.samples?.first?.paceSecPerKm, Self.gpsPace)
        var rowing = makeWalk(pedometerOffsets: nil, sport: .row)
        rowing.workoutMetadata?.distanceSource = .erg
        let row = try XCTUnwrap(HealthDataShaping.session(rowing, sharing: .withoutAppleHealth))
        XCTAssertEqual(row.workoutMetadata?.samples?.first?.paceSecPerKm, Self.gpsPace)
    }

    /// The stored pace at Stop goes unless the snapshot records it was
    /// measured otherwise; one saved before that was recorded goes too.
    func testTheStoredPaceAtStopIsWithheldUnlessMeasuredOtherwise() throws {
        for (recorded, kept) in [("true", false), ("false", true)] {
            var walk = makeWalk(pedometerOffsets: [])
            walk.aiContext?[HealthDataShaping.paceFromPedometerContextKey] = recorded
            let shaped = try XCTUnwrap(HealthDataShaping.session(walk, sharing: .withoutAppleHealth))
            XCTAssertEqual(shaped.aiContext?[HealthDataShaping.paceContextKey] != nil, kept, recorded)
            XCTAssertEqual(shaped.aiContext?[HealthDataShaping.distanceContextKey], "3200.0", "the GPS distance stays")
        }
        let unrecorded = try XCTUnwrap(HealthDataShaping.session(makeWalk(pedometerOffsets: []), sharing: .withoutAppleHealth))
        XCTAssertTrue(HealthDataShaping.paceContextKeys.isDisjoint(with: unrecorded.aiContext?.keys.map { $0 } ?? []))
    }

    func testThePedometerMarksAreSavedAndAnOlderRecordReadsUnmarked() throws {
        var metadata = WorkoutMetadata(sport: .run)
        metadata.pedometerOffsets = [4, 9]
        XCTAssertEqual(try JSONDecoder().decode(WorkoutMetadata.self, from: JSONEncoder().encode(metadata)).pedometerOffsets, [4, 9])
        metadata.pedometerOffsets = []
        XCTAssertEqual(try JSONDecoder().decode(WorkoutMetadata.self, from: JSONEncoder().encode(metadata)).pedometerOffsets, [])
        let older = try JSONDecoder().decode(WorkoutMetadata.self, from: Data(#"{"schemaVersion":1,"sport":"run"}"#.utf8))
        XCTAssertNil(older.pedometerOffsets)
        XCTAssertEqual(older.pedometerRows, .all)
    }

    /// A trim keeps the marks of the rows it keeps; unmarked rows stay
    /// unmarked rather than reading as marked none.
    func testATrimKeepsTheMarksOfTheRowsItKeeps() {
        let kept = (0 ..< 5).map { WorkoutSample(offsetSec: $0) }
        XCTAssertEqual(WorkoutMetadata.pedometerOffsets([7, 3, 1], in: kept), [1, 3])
        XCTAssertEqual(WorkoutMetadata.pedometerOffsets([7], in: kept), [])
        XCTAssertNil(WorkoutMetadata.pedometerOffsets(nil, in: kept))
    }

    func testTheCrashBackupKeepsThePedometerMarks() throws {
        let backup = try WorkoutTrackBackup(directory: temporaryBackupFolder())
        let id = UUID()
        defer { backup.discard(id) }
        let samples = (0 ..< 3).map { WorkoutSample(offsetSec: $0, heartRate: 120) }
        backup.appendIncremental(
            sessionId: id, sport: .walk, startDate: start, track: [], samples: Array(samples.prefix(2)),
            healthKitHROffsets: [], pedometerOffsets: [1], barometricSamples: []
        )
        backup.appendIncremental(
            sessionId: id, sport: .walk, startDate: start, track: [], samples: samples,
            healthKitHROffsets: [], pedometerOffsets: [1, 2], barometricSamples: []
        )
        XCTAssertEqual(try XCTUnwrap(backup.retrieve(id)).pedometerOffsets, [1, 2])
    }

    /// A backup marked none says so; one whose header predates the marks
    /// reads as unmarked.
    func testABackupWithoutPedometerRowsMarksNoneAndAnOlderOneReadsUnmarked() throws {
        let backup = try WorkoutTrackBackup(directory: temporaryBackupFolder())
        let id = UUID()
        defer { backup.discard(id) }
        backup.appendIncremental(
            sessionId: id, sport: .walk, startDate: start, track: [], samples: [WorkoutSample(offsetSec: 0)],
            healthKitHROffsets: [], barometricSamples: []
        )
        XCTAssertEqual(try XCTUnwrap(backup.retrieve(id)).pedometerOffsets, [])
        let older = try JSONDecoder().decode(
            WorkoutTrackBackup.Header.self,
            from: JSONEncoder().encode(WorkoutTrackBackup.Header(sessionId: id, sport: .walk, startDate: start, createdAt: start))
        )
        XCTAssertNil(older.marksPedometerRows)
    }

    /// A backup is kept while the archived copy leaves a pedometer row it
    /// holds unmarked; an archived copy unmarked throughout reads every row
    /// as the pedometer's and covers it.
    func testABackupStaysWhileTheArchiveLeavesAPedometerRowUnmarked() {
        let backedUp = WorkoutTrackBackup.Recovered(
            header: .init(sessionId: UUID(), sport: .walk, startDate: start, createdAt: start),
            track: [], samples: [WorkoutSample(offsetSec: 0), WorkoutSample(offsetSec: 1)], healthKitHROffsets: [],
            pedometerOffsets: [1], barometricSamples: [], pauseEvents: [], sensorFixes: [], sensorBarometer: [], effortTags: nil
        )
        for (archivedMarks, missing) in [([Int]?.some([]), true), ([1], false), (nil, false)] {
            var archived = makeWalk(pedometerOffsets: archivedMarks)
            archived.workoutMetadata?.samples = [WorkoutSample(offsetSec: 0), WorkoutSample(offsetSec: 1)]
            let streams = WorkoutBackupCoverage.missingStreams(of: backedUp, in: archived, trackReplaced: false)
            XCTAssertEqual(streams.contains("pedometer rows"), missing, "\(String(describing: archivedMarks))")
        }
    }

    /// The marks are not Apple Health data: they travel to iCloud, and a
    /// copy from a build that does not keep them gets this device's back.
    func testThePedometerMarksTravelToICloudAndStayOnAnOlderCopy() {
        let local = makeWalk(pedometerOffsets: [1])
        XCTAssertEqual(CloudSessionPayload.uploadable(local).workoutMetadata?.pedometerOffsets, [1])
        var merged = CloudSessionPayload.uploadable(local)
        merged.workoutMetadata?.pedometerOffsets = nil
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.pedometerOffsets, [1])
    }

    // MARK: - Past workouts a live workout is compared with

    /// The climb and past passes a training provider is told about come
    /// from past tracks without the pedometer's paces, and without a route
    /// read from Apple Health.
    func testPastTracksLeaveOutPedometerPacesAndAppleWatchRoutes() throws {
        let marked = makeTrackedRun(pedometerOffsets: Array(0 ... 120))
        let wholeTrack = try XCTUnwrap(PlaceHistory.tracks(from: marked).first)
        XCTAssertTrue(wholeTrack.points.contains { $0.paceSecPerKm == Self.pedometerPace }, "the premise: the whole track carries the pace")
        let shaped = try XCTUnwrap(HealthDataShaping.session(marked, sharing: .withoutAppleHealth))
        XCTAssertFalse(PlaceHistory.tracks(from: shaped).flatMap(\.points).contains { $0.paceSecPerKm != nil })

        var watchRoute = makeTrackedRun(pedometerOffsets: [])
        watchRoute.workoutMetadata?.routeFromAppleHealth = true
        XCTAssertFalse(PlaceHistory.tracks(from: watchRoute).isEmpty)
        let shapedRoute = try XCTUnwrap(HealthDataShaping.session(watchRoute, sharing: .withoutAppleHealth))
        XCTAssertTrue(PlaceHistory.tracks(from: shapedRoute).isEmpty)
    }

    /// The sport average pace a training provider's live copy carries leaves
    /// out a distance measured along an Apple Watch route.
    func testTheStartHistoryLeavesOutADistanceAlongAnAppleWatchRoute() {
        var gps = makeWalk(pedometerOffsets: [])
        gps.workoutMetadata?.activeSeconds = 1_920
        var watch = makeWalk(pedometerOffsets: [])
        watch.workoutMetadata?.activeSeconds = 960
        watch.workoutMetadata?.distanceSource = .appleHealth
        watch.workoutMetadata?.routeFromAppleHealth = true
        let figures = WorkoutSessionLifecycle.historyFigures(from: [gps, watch], sport: .walk)
        XCTAssertEqual(figures.baselines.avgPaceSecPerKm ?? 0, 2_880 * 1_000 / 6_400, accuracy: 0.5)
        XCTAssertEqual(figures.baselinesWithoutAppleHealth.avgPaceSecPerKm ?? 0, 600, accuracy: 0.5)
    }

    // MARK: - Figures worked out from the profile

    /// A max heart rate set by formula from a birthday Apple Health filled
    /// in would give the age back through a saved workout's zone times and
    /// its stored max: they are binned again at the max without it.
    func testAStoredWorkoutsZonesAndMaxCarryNoAgeFromAppleHealth() throws {
        let settings = healthFilledSettings()
        let rows = (0 ..< 120).map { WorkoutSample(offsetSec: $0, heartRate: 140) }
        let stored = WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: rows, userMaxHR: settings.effectiveMaxHR)
        var run = makeWalk(pedometerOffsets: [])
        run.workoutMetadata?.samples = rows
        run.workoutMetadata?.maxHeartRateFromAppleHealth = true
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot(
            hrZoneSeconds: stored.seconds, dominantHRZone: stored.dominantZone, dominantHRZonePercent: stored.dominantPercent
        )
        run.aiContext?[HealthDataShaping.maxHeartRateContextKey] = String(settings.effectiveMaxHR)

        let shaped = try XCTUnwrap(HealthDataShaping.session(run, sharing: .withoutAppleHealth, settings: settings))
        let withoutAge = WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: rows, userMaxHR: UserSettings().effectiveMaxHR)
        XCTAssertNotEqual(withoutAge.dominantZone, stored.dominantZone, "the premise: the age moves the zone")
        XCTAssertEqual(shaped.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, withoutAge.seconds)
        XCTAssertEqual(shaped.workoutMetadata?.analysisSnapshot?.dominantHRZone, withoutAge.dominantZone)
        XCTAssertEqual(shaped.aiContext?[HealthDataShaping.maxHeartRateContextKey], String(UserSettings().effectiveMaxHR))

        let whole = try XCTUnwrap(HealthDataShaping.session(run, sharing: .allData, settings: settings))
        XCTAssertEqual(whole.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, stored.seconds)
    }

    /// A reader with no settings to work them out from gets none.
    func testWithoutSettingsTheProfileFiguresAreLeftOut() throws {
        var run = makeWalk(pedometerOffsets: [])
        run.workoutMetadata?.activeKilocalories = 300
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot(
            hrZoneSeconds: [60, 0, 0, 0, 0], dominantHRZone: 1, dominantHRZonePercent: 100, calorieRatePerHour: 600, estimatedTotalCalories: 300
        )
        run.aiContext?[HealthDataShaping.maxHeartRateContextKey] = "165"
        let shaped = try XCTUnwrap(HealthDataShaping.session(run, sharing: .withoutAppleHealth))
        let snapshot = try XCTUnwrap(shaped.workoutMetadata?.analysisSnapshot)
        XCTAssertNil(snapshot.hrZoneSeconds)
        XCTAssertNil(snapshot.dominantHRZone)
        XCTAssertNil(snapshot.estimatedTotalCalories)
        XCTAssertNil(shaped.workoutMetadata?.activeKilocalories)
        XCTAssertNil(shaped.aiContext?[HealthDataShaping.maxHeartRateContextKey])
    }

    /// The active energy was worked out at the body weight in effect, which
    /// Apple Health may have supplied: a training provider gets it at the
    /// weight of the settings it sees.
    func testAStoredWorkoutsEnergyCarriesNoWeightFromAppleHealth() throws {
        let settings = healthFilledSettings()
        var run = makeWalk(pedometerOffsets: [])
        let metadata = try XCTUnwrap(run.workoutMetadata)
        let atHealthWeight = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: metadata, bodyWeightKg: 93))
        run.workoutMetadata?.activeKilocalories = atHealthWeight
        run.workoutMetadata?.bodyWeightFromAppleHealth = true
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot(calorieRatePerHour: atHealthWeight * 2, estimatedTotalCalories: atHealthWeight)

        let shaped = try XCTUnwrap(HealthDataShaping.session(run, sharing: .withoutAppleHealth, settings: settings))
        let expected = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: metadata, bodyWeightKg: UserSettings().effectiveBodyWeightKg))
        XCTAssertNotEqual(expected, atHealthWeight, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(shaped.workoutMetadata?.activeKilocalories), expected, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(shaped.workoutMetadata?.analysisSnapshot?.estimatedTotalCalories), expected, accuracy: 0.01)
    }

    /// A workout saved before it recorded whether its figures rest on Apple
    /// Health has them worked out again from the settings without what Apple
    /// Health filled, as a marked one does: the stored figures never reach
    /// the provider, and the new ones carry nothing from Apple Health.
    func testAWorkoutSavedWithoutTheRecordHasItsProfileFiguresWorkedOutAgain() throws {
        let settings = healthFilledSettings()
        let rows = (0 ..< 120).map { WorkoutSample(offsetSec: $0, heartRate: 140) }
        let stored = WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: rows, userMaxHR: settings.effectiveMaxHR)
        var run = makeWalk(pedometerOffsets: [])
        run.workoutMetadata?.samples = rows
        run.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot(
            hrZoneSeconds: stored.seconds, dominantHRZone: stored.dominantZone, dominantHRZonePercent: stored.dominantPercent
        )
        run.aiContext?[HealthDataShaping.maxHeartRateContextKey] = String(settings.effectiveMaxHR)
        XCTAssertNil(run.workoutMetadata?.maxHeartRateFromAppleHealth, "the premise: saved without the record")

        let shaped = try XCTUnwrap(HealthDataShaping.session(run, sharing: .withoutAppleHealth, settings: settings))
        let withoutAge = WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: rows, userMaxHR: UserSettings().effectiveMaxHR)
        XCTAssertEqual(shaped.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, withoutAge.seconds)
        XCTAssertEqual(shaped.aiContext?[HealthDataShaping.maxHeartRateContextKey], String(UserSettings().effectiveMaxHR))
    }

    // MARK: - Names of saved routes a workout keeps

    /// The names of the saved routes a workout followed or was estimated
    /// along stay away from a training provider when the route may be Apple
    /// Health's, marked so or saved before the mark was kept, and reach it
    /// otherwise.
    func testAStoredRouteNameThatMayBeAppleHealthsIsWithheld() throws {
        for (mark, withheld) in [(Bool?.some(true), true), (nil, true), (false, false)] {
            let shaped = try XCTUnwrap(HealthDataShaping.session(makeNamedRouteWalk(mark: mark), sharing: .withoutAppleHealth))
            XCTAssertEqual(shaped.workoutMetadata?.recognizedRouteName == nil, withheld, "\(String(describing: mark))")
            XCTAssertEqual(shaped.workoutMetadata?.extrapolationRouteName == nil, withheld, "\(String(describing: mark))")
            guard case let .record(tree) = StoredSessionTree.storedRecordTree(of: shaped),
                  case let .record(workout) = tree["workoutMetadata"] else { return XCTFail("no stored record") }
            XCTAssertEqual(workout["recognizedRouteName"] == nil, withheld)
            XCTAssertEqual(workout["extrapolationRouteName"] == nil, withheld)
        }
        let whole = try XCTUnwrap(HealthDataShaping.session(makeNamedRouteWalk(mark: true), sharing: .allData))
        XCTAssertEqual(whole.workoutMetadata?.recognizedRouteName, "Lake loop")
    }

    /// The upload leaves the same names out, and this device puts its own
    /// back with their marks on pull, a trimmed copy's route name included.
    func testAStoredRouteNameThatMayBeAppleHealthsStaysOffICloudAndComesBack() {
        let local = makeNamedRouteWalk(mark: true)
        var trimmed = CloudSessionPayload.uploadable(local)
        XCTAssertNil(trimmed.workoutMetadata?.recognizedRouteName)
        XCTAssertNil(trimmed.workoutMetadata?.extrapolationRouteName)
        XCTAssertEqual(trimmed.workoutMetadata?.recognizedRouteFromAppleHealth, true, "the mark travels")
        trimmed.endDate = local.endDate?.addingTimeInterval(-60)
        CloudSessionPayload.restoringLocalOnlyFields(into: &trimmed, from: local)
        XCTAssertEqual(trimmed.workoutMetadata?.recognizedRouteName, "Lake loop")
        XCTAssertEqual(trimmed.workoutMetadata?.extrapolationRouteName, "Lake loop")
        XCTAssertEqual(trimmed.workoutMetadata?.recognizedRouteFromAppleHealth, true)

        let phoneRoute = CloudSessionPayload.uploadable(makeNamedRouteWalk(mark: false))
        XCTAssertEqual(phoneRoute.workoutMetadata?.recognizedRouteName, "Lake loop")
    }

    /// A rebuild that keeps the archived copy's route name keeps its mark.
    func testARebuildKeepsTheArchivedRouteNamesMark() {
        let archived = makeNamedRouteWalk(mark: true)
        var rebuilt = makeWalk(pedometerOffsets: [])
        WorkoutRecoveryService.carryForward(from: archived, into: &rebuilt)
        XCTAssertEqual(rebuilt.workoutMetadata?.recognizedRouteName, "Lake loop")
        XCTAssertEqual(rebuilt.workoutMetadata?.recognizedRouteFromAppleHealth, true)
    }

    // MARK: - Saved routes read from Apple Health

    func testASavedRouteMadeFromAnAppleWatchRouteKeepsTheMark() throws {
        var recovered = makeTrackedRun(pedometerOffsets: [])
        recovered.workoutMetadata?.routeFromAppleHealth = true
        let saved = try XCTUnwrap(SavedRoute.from(session: recovered, name: "Loop"))
        XCTAssertEqual(saved.routeFromAppleHealth, true)
        XCTAssertEqual(saved.toRoute().fromAppleHealth, true)
        let phone = try XCTUnwrap(SavedRoute.from(session: makeTrackedRun(pedometerOffsets: []), name: "Loop"))
        XCTAssertEqual(phone.routeFromAppleHealth, false, "a route the phone recorded says so")
        XCTAssertEqual(phone.toRoute().fromAppleHealth, false)
        let decoded = try JSONDecoder().decode(SavedRoute.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded.routeFromAppleHealth, true)
    }

    func testATrainingProviderIsNotGivenASavedRouteReadFromAppleHealth() throws {
        var recovered = makeTrackedRun(pedometerOffsets: [])
        recovered.workoutMetadata?.routeFromAppleHealth = true
        let watch = try XCTUnwrap(SavedRoute.from(session: recovered, name: "Watch loop"))
        let phone = try XCTUnwrap(SavedRoute.from(session: makeTrackedRun(pedometerOffsets: []), name: "Phone loop"))
        XCTAssertEqual(HealthDataShaping.savedRoutes([watch, phone], sharing: .withoutAppleHealth).map(\.name), ["Phone loop"])
        XCTAssertEqual(HealthDataShaping.savedRoutes([watch, phone], sharing: .allData).map(\.name), ["Watch loop", "Phone loop"])
    }

    /// A route saved before where it came from was kept may be an Apple
    /// Watch route a crash recovery read: a training provider is not given
    /// it, and a workout following it gives none of its climbs or topology.
    func testASavedRouteThatDoesNotSayWhereItCameFromIsWithheld() throws {
        let saved = try XCTUnwrap(SavedRoute.from(session: makeTrackedRun(pedometerOffsets: []), name: "Old loop"))
        let legacy = try JSONDecoder().decode(SavedRoute.self, from: Self.withoutRouteMark(JSONEncoder().encode(saved)))
        XCTAssertNil(legacy.routeFromAppleHealth, "the premise: a route saved before the mark")
        XCTAssertTrue(legacy.mayBeFromAppleHealth)
        XCTAssertEqual(legacy.toRoute().fromAppleHealth, true)
        XCTAssertEqual(HealthDataShaping.savedRoutes([legacy, saved], sharing: .withoutAppleHealth).map(\.id), [saved.id])
        XCTAssertEqual(HealthDataShaping.savedRoutes([legacy, saved], sharing: .allData).count, 2)
    }

    /// A route-library file entry without its `routeFromAppleHealth` key, as
    /// a build that did not keep it wrote.
    private static func withoutRouteMark(_ encoded: Data) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["routeFromAppleHealth"] = nil
        return try JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - Trends in the AI snapshot

    /// The drift and decoupling the recorder kept at Stop were worked out
    /// from every row: a training provider is given them only when no row's
    /// heart rate came from Apple Health, and the decoupling only when no
    /// row's pace may be the pedometer's.
    func testTheStoredTrendsFollowTheRowsTheyCameFrom() throws {
        let trends = [HealthDataShaping.heartRateDriftContextKey: "6.20", HealthDataShaping.aerobicDecouplingContextKey: "4.10"]
        var strap = makeTrackedRun(pedometerOffsets: [])
        strap.aiContext = trends
        let strapShaped = try XCTUnwrap(HealthDataShaping.session(strap, sharing: .withoutAppleHealth)?.aiContext)
        XCTAssertEqual(strapShaped[HealthDataShaping.heartRateDriftContextKey], "6.20")
        XCTAssertEqual(strapShaped[HealthDataShaping.aerobicDecouplingContextKey], "4.10")

        var pedometer = makeTrackedRun(pedometerOffsets: [3])
        pedometer.aiContext = trends
        let pedometerShaped = try XCTUnwrap(HealthDataShaping.session(pedometer, sharing: .withoutAppleHealth)?.aiContext)
        XCTAssertEqual(pedometerShaped[HealthDataShaping.heartRateDriftContextKey], "6.20")
        XCTAssertNil(pedometerShaped[HealthDataShaping.aerobicDecouplingContextKey])

        var wrist = makeTrackedRun(pedometerOffsets: [])
        wrist.aiContext = trends
        wrist.workoutMetadata?.healthKitHROffsets = [5]
        let wristShaped = try XCTUnwrap(HealthDataShaping.session(wrist, sharing: .withoutAppleHealth)?.aiContext)
        XCTAssertNil(wristShaped[HealthDataShaping.heartRateDriftContextKey])
        XCTAssertNil(wristShaped[HealthDataShaping.aerobicDecouplingContextKey])
        XCTAssertEqual(HealthDataShaping.session(wrist, sharing: .allData)?.aiContext, trends)
    }

    /// iCloud follows the same rule, and this device puts its own trends
    /// back on the pulled copy.
    func testTheStoredTrendsStayOffICloudAndComeBack() {
        let trends = [HealthDataShaping.heartRateDriftContextKey: "6.20", HealthDataShaping.aerobicDecouplingContextKey: "4.10"]
        var wrist = makeTrackedRun(pedometerOffsets: [])
        wrist.aiContext = trends
        wrist.workoutMetadata?.healthKitHROffsets = [5]
        var pulled = CloudSessionPayload.uploadable(wrist)
        XCTAssertNil(pulled.aiContext?[HealthDataShaping.heartRateDriftContextKey])
        XCTAssertNil(pulled.aiContext?[HealthDataShaping.aerobicDecouplingContextKey])
        CloudSessionPayload.restoringLocalOnlyFields(into: &pulled, from: wrist)
        XCTAssertEqual(pulled.aiContext?[HealthDataShaping.heartRateDriftContextKey], "6.20")
    }

    /// A workout following a route read from Apple Health, or a route that
    /// does not say where it came from, gives a training provider no route.
    func testTheLiveRouteReadFromAppleHealthIsLeftOutForATrainingProvider() {
        for (mark, kept) in [(Bool?.some(true), false), (nil, false), (false, true)] {
            var live = makeLive()
            live.recognizedRouteName = "Watch loop"
            live.routeTotalDistanceMeters = 5_000
            live.routeClimbCount = 2
            live.routeFromAppleHealth = mark
            let shaped = live.withoutAppleHealthReadings(profile: LiveHeartRateProfile.withoutAppleHealth(settings: UserSettings(), rows: []))
            XCTAssertEqual(shaped.recognizedRouteName != nil, kept, "\(String(describing: mark))")
            XCTAssertEqual(shaped.routeTotalDistanceMeters != nil, kept, "\(String(describing: mark))")
            XCTAssertEqual(shaped.routeClimbCount != nil, kept, "\(String(describing: mark))")
        }
    }

    func testTheCoachSheetLeavesOutAClimbAlongARouteReadFromAppleHealth() {
        let sources = LiveHeartRateSources(currentFromWatch: false, peakFromWatch: false, averageIncludesWatch: false)
        let distance = LiveDistanceSources(current: .gps, paceFromPedometer: false, rowsIncludePedometer: false)
        let profile = { LiveHeartRateProfile.withoutAppleHealth(settings: UserSettings(), rows: []) }
        for (mark, kept) in [(Bool?.some(true), false), (false, true)] {
            var context = makeCoachContext()
            context.upcomingClimb = .init(distanceMeters: 300, gradePercent: 6, lengthMeters: 400, gainMeters: 24)
            context.routeFromAppleHealth = mark
            let limited = context.limited(to: .withoutAppleHealth, heartRate: sources, distance: distance, profile: profile)
            XCTAssertEqual(limited.upcomingClimb != nil, kept, "\(String(describing: mark))")
            XCTAssertEqual(context.limited(to: .allData, heartRate: sources, distance: distance, profile: profile).upcomingClimb != nil, true)
        }
    }

    // MARK: - iCloud restore of a route Apple Health supplied

    /// The pulled copy of the same span gets this device's route and
    /// distance back; a copy another device trimmed does not get the
    /// untrimmed ones, and keeps its mark.
    func testTheRestoreFollowsATrimMadeOnAnotherDevice() {
        let local = makeAppleWatchRouteWalk()
        var sameSpan = CloudSessionPayload.uploadable(local)
        CloudSessionPayload.restoringLocalOnlyFields(into: &sameSpan, from: local)
        XCTAssertEqual(sameSpan.workoutMetadata?.gpsPolyline, local.workoutMetadata?.gpsPolyline)
        XCTAssertEqual(sameSpan.workoutMetadata?.distanceMeters, 3_200)

        var trimmed = CloudSessionPayload.uploadable(local)
        trimmed.endDate = local.endDate?.addingTimeInterval(-600)
        CloudSessionPayload.restoringLocalOnlyFields(into: &trimmed, from: local)
        XCTAssertNil(trimmed.workoutMetadata?.gpsPolyline)
        XCTAssertNil(trimmed.workoutMetadata?.splits)
        XCTAssertNil(trimmed.workoutMetadata?.distanceMeters)
        XCTAssertEqual(trimmed.workoutMetadata?.routeFromAppleHealth, true)
    }

    func testTwoCopiesSpanTheSameTimeToTheSecond() {
        var copy = makeWalk(pedometerOffsets: [])
        let original = copy
        copy.endDate = original.endDate?.addingTimeInterval(0.4)
        XCTAssertTrue(copy.spansSameTime(as: original))
        copy.endDate = original.endDate?.addingTimeInterval(-60)
        XCTAssertFalse(copy.spansSameTime(as: original))
    }

    // MARK: - Fixtures

    /// A crash backup folder of the test's own, removed when it ends, so the
    /// test never writes or reads the app's workout backups.
    private func temporaryBackupFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoredWorkoutSharingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { XCTAssertNoThrow(try FileManager.default.removeItem(at: directory)) }
        return directory
    }

    /// A walk on a saved route, with a route estimate along it, both named,
    /// marked as given (nil: saved before the mark was kept).
    private func makeNamedRouteWalk(mark: Bool?) -> HRVSession {
        var walk = makeWalk(pedometerOffsets: [])
        walk.workoutMetadata?.recognizedRouteName = "Lake loop"
        walk.workoutMetadata?.recognizedRouteFromAppleHealth = mark
        walk.workoutMetadata?.extrapolatedTRIMP = 40
        walk.workoutMetadata?.extrapolationRouteName = "Lake loop"
        walk.workoutMetadata?.extrapolationRouteFromAppleHealth = mark
        return walk
    }

    /// Settings whose birthday and weight Apple Health filled in.
    private func healthFilledSettings() -> UserSettings {
        var settings = UserSettings()
        settings.birthday = Calendar.current.date(byAdding: .year, value: -61, to: Date())
        settings.bodyWeightKg = 93
        settings.profileFieldsFromHealth = [.birthday, .bodyWeight]
        return settings
    }

    /// A GPS walk whose rows at `pedometerOffsets` carry the pedometer's
    /// pace and the others the GPS's; nil marks are a walk saved before the
    /// rows were marked.
    private func makeWalk(pedometerOffsets: [Int]?, sport: Sport = .walk) -> HRVSession {
        var metadata = WorkoutMetadata(sport: sport)
        metadata.distanceMeters = 3_200
        metadata.distanceSource = .gps
        metadata.pedometerOffsets = pedometerOffsets
        metadata.samples = (0 ..< 3).map { second in
            let pace = pedometerOffsets?.contains(second) == true ? Self.pedometerPace : Self.gpsPace
            return WorkoutSample(offsetSec: second, heartRate: 110, distanceMeters: Double(second) * 2, paceSecPerKm: pace, mets: 3.5)
        }
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(1_920)
        session.workoutMetadata = metadata
        session.aiContext = [
            "sport": sport.rawValue, HealthDataShaping.distanceContextKey: "3200.0", HealthDataShaping.paceContextKey: "600.0",
            HealthDataShaping.speedContextKey: "1.67", HealthDataShaping.gradeAdjustedPaceContextKey: "590.0"
        ]
        return session
    }

    /// A two-minute run north with a fix every 10 s, every row carrying the
    /// pedometer's pace sentinel.
    private func makeTrackedRun(pedometerOffsets: [Int]) -> HRVSession {
        let origin = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)
        var fixes: [CLLocation] = []
        var samples: [WorkoutSample] = []
        for second in 0 ... 120 {
            if second.isMultiple(of: 10) {
                let coordinate = CLLocationCoordinate2D(latitude: origin.latitude + Double(second) * 3 / 111_000, longitude: origin.longitude)
                fixes.append(CLLocation(
                    coordinate: coordinate, altitude: 50, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(Double(second))
                ))
            }
            samples.append(WorkoutSample(
                offsetSec: second, heartRate: 150, distanceMeters: Double(second) * 3, paceSecPerKm: Self.pedometerPace,
                cadenceStepsPerMin: nil, altitudeMeters: 50, alpha1: nil, mets: nil, powerWatts: nil
            ))
        }
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(120)
        session.state = .complete
        var metadata = WorkoutMetadata(sport: .run)
        metadata.distanceMeters = 360
        metadata.distanceSource = .gps
        metadata.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: fixes)
        metadata.gpsFixTimes = WorkoutAnalyzer.encodeFixTimes(track: fixes)
        metadata.samples = samples
        metadata.pedometerOffsets = pedometerOffsets
        session.workoutMetadata = metadata
        return session
    }

    /// A walk a crash recovery rebuilt with an Apple Watch workout's route,
    /// its splits and the distance measured along it.
    private func makeAppleWatchRouteWalk() -> HRVSession {
        var walk = makeWalk(pedometerOffsets: [])
        walk.workoutMetadata?.distanceSource = .appleHealth
        walk.workoutMetadata?.gpsPolyline = Data("watch route".utf8)
        walk.workoutMetadata?.routeFromAppleHealth = true
        walk.workoutMetadata?.splits = [Split(
            index: 1, distanceMeters: 1_000, durationSeconds: 600, averageHR: 110, averagePaceSecPerKm: 600, elevationGainMeters: 2
        )]
        return walk
    }

    private func makeLive() -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: 150, peakHR: 162, userMaxHR: 188,
            beatCount: 2_200, distanceMeters: 2_500, stepCount: 0, cadenceStepsPerMin: nil, elevationGainMeters: 18,
            alpha1: nil, alpha1Band: "Unknown", alpha1Status: "warmup", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 84, gpsAccuracyMeters: 5, currentPaceSecPerKm: 330, currentSpeedMS: 2.9, powerWatts: nil, currentMETs: nil,
            recentSplitPaces: [328, 331], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        )
    }

    private func makeCoachContext() -> WorkoutAIContext {
        WorkoutAIContext(
            sport: .run, nowAt: Date(), sessionStart: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: 150, peakHR: 162,
            userMaxHR: 188, hrDriftPercent: nil, alpha1: nil, band: .unknown, alpha1FitQuality: nil, alpha1Status: .warmup(fractionReady: 0),
            distanceMeters: 2_500, currentPaceSecPerKm: 330, currentSpeedMS: 1000 / 330, cadenceStepsPerMin: nil,
            powerWatts: nil, footPodActive: false, currentMETs: nil, recentSplitPaces: [330], currentLatitude: nil, currentLongitude: nil,
            currentAltitudeMeters: nil, currentHeadingDegrees: nil, gpsAccuracyMeters: nil, elevationGainMeters: 0, currentGradePercent: nil,
            upcomingClimb: nil, routeTopology: nil, weather: nil, strapConnected: true, strapSilentSec: nil, wristHeartRateLive: false,
            currentRoadName: nil, currentLocality: nil, currentAdministrativeArea: nil, currentCountryCode: nil, currentCompactAddress: nil,
            currentNearestCrossStreet: nil, currentNearestIntersection: nil, sessionAverageHR: nil, reverseSplitDeltaSecPerKm: nil,
            liveHRDriftPercent: nil, recentHRSlopeBpm: nil, aerobicDecouplingPercent: nil, cadenceDriftSpm: nil, gradeAdjustedPaceSecPerKm: nil,
            recentSplitGradeAdjustedPaces: [], projectedMinutesUntilFade: nil, historicalSportAvgPaceSecPerKm: nil, historicalSportAvgHR: nil,
            historicalSportAvgAlpha1: nil, historicalSportSampleCount: 0, todayRecoveryScore: nil, todayTrainingReadiness: nil, todayATL: nil,
            todayCTL: nil, todayTSB: nil, projectedDaysUntilFresh: nil, projectedTSBTomorrowSteadyState: nil, recoveryHoursNeeded: nil,
            zone1Sec: 0, zone2Sec: 0, zone3Sec: 0, zone4Sec: 0, zone5Sec: 0, dominantZone: nil, predictedRaceTime5KSec: nil,
            predictedRaceTime10KSec: nil, predictedRaceTimeHalfSec: nil, predictedRaceTimeMarathonSec: nil, userUnits: .metric,
            targetZone: nil, activeThresholds: [], thresholdBreachSec: [:]
        )
    }
}
