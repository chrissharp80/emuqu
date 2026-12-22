import CoreLocation
@testable import Emuqu
import XCTest

/// A workout's saved distance carries the sensor it came from
/// (`WorkoutDistanceSource`). The iPhone pedometer's distance, and every pace
/// measured from it, is kept from a provider that may train on its input
/// (`HealthDataShaping`) and out of iCloud (`CloudSessionPayload`), and so is
/// a distance Apple Health supplied; GPS, foot-pod and erg distances go to
/// both.
@MainActor
final class WorkoutDistanceSourceTests: XCTestCase {
    // MARK: - The leading sensor

    func testTheLargestDistanceNamesItsSensor() {
        XCTAssertEqual(WorkoutDistanceSource.leading(gps: 900, pedometer: 1_200, footPod: 0).source, .pedometer)
        XCTAssertEqual(WorkoutDistanceSource.leading(gps: 900, pedometer: 1_200, footPod: 1_300).source, .footPod)
        XCTAssertEqual(WorkoutDistanceSource.leading(gps: 1_400, pedometer: 1_200, footPod: 1_300).source, .gps)
        XCTAssertEqual(WorkoutDistanceSource.leading(gps: 900, pedometer: 1_200, footPod: 0).meters, 1_200)
    }

    /// A tie is never called the pedometer's, and no distance has no source.
    func testATieGoesToGPSThenTheFootPod() {
        XCTAssertEqual(WorkoutDistanceSource.leading(gps: 1_000, pedometer: 1_000, footPod: 1_000).source, .gps)
        XCTAssertEqual(WorkoutDistanceSource.leading(gps: 0, pedometer: 1_000, footPod: 1_000).source, .footPod)
        XCTAssertNil(WorkoutDistanceSource.leading(gps: 0, pedometer: 0, footPod: 0).source)
    }

    // MARK: - Storage

    func testTheSourceSurvivesASaveAndRead() throws {
        var metadata = WorkoutMetadata(sport: .treadmill)
        metadata.distanceMeters = 5_000
        metadata.distanceSource = .pedometer
        let decoded = try JSONDecoder().decode(WorkoutMetadata.self, from: JSONEncoder().encode(metadata))
        XCTAssertEqual(decoded.distanceSource, .pedometer)
    }

    /// A workout saved before the source was kept reads as unknown.
    func testAWorkoutSavedWithoutTheSourceReadsAsUnknown() throws {
        let json = Data(#"{"schemaVersion":1,"sport":"run","distanceMeters":5000}"#.utf8)
        let decoded = try JSONDecoder().decode(WorkoutMetadata.self, from: json)
        XCTAssertNil(decoded.distanceSource)
        XCTAssertEqual(decoded.distanceMeters, 5_000)
    }

    /// A source a newer build added reads as unknown instead of losing the
    /// workout.
    func testASourceThisBuildDoesNotKnowReadsAsUnknown() throws {
        let json = Data(#"{"schemaVersion":1,"sport":"run","distanceMeters":5000,"distanceSource":"radar"}"#.utf8)
        let decoded = try JSONDecoder().decode(WorkoutMetadata.self, from: json)
        XCTAssertNil(decoded.distanceSource)
        XCTAssertEqual(decoded.distanceMeters, 5_000)
    }

    // MARK: - A provider that may train on its input

    func testAPedometerDistanceAndItsPacesAreWithheldFromATrainingProvider() throws {
        let shaped = try XCTUnwrap(HealthDataShaping.session(makeWalk(source: .pedometer), sharing: .withoutAppleHealth))
        let metadata = try XCTUnwrap(shaped.workoutMetadata)
        XCTAssertNil(metadata.distanceMeters)
        XCTAssertTrue(metadata.samples?.allSatisfy { $0.distanceMeters == nil && $0.paceSecPerKm == nil } == true)
        XCTAssertNil(metadata.analysisSnapshot?.strideLengthMeters)
        XCTAssertNil(metadata.analysisSnapshot?.gradeAdjustedPaceSecPerKm)
        XCTAssertTrue(HealthDataShaping.distanceAndPaceContextKeys.isDisjoint(with: shaped.aiContext?.keys.map { $0 } ?? []))
    }

    /// The METs banded from a pedometer pace go with the pace, from the rows
    /// and the AI snapshot; the strap's heart rate stays.
    func testTheMETsBandedFromAPedometerPaceAreWithheld() throws {
        let shaped = try XCTUnwrap(HealthDataShaping.session(makeWalk(source: .pedometer), sharing: .withoutAppleHealth))
        let rows = try XCTUnwrap(shaped.workoutMetadata?.samples)
        XCTAssertTrue(rows.allSatisfy { $0.mets == nil && $0.heartRate != nil })
        XCTAssertNil(shaped.aiContext?["current_mets"])
        XCTAssertEqual(shaped.aiContext?["sport"], "walk")
    }

    /// The METs banded from a GPS pace stay.
    func testTheMETsBandedFromAGPSPaceStay() throws {
        let shaped = try XCTUnwrap(HealthDataShaping.session(makeWalk(source: .gps), sharing: .withoutAppleHealth))
        XCTAssertTrue(shaped.workoutMetadata?.samples?.allSatisfy { $0.mets == 3.5 } == true)
    }

    func testAGPSFootPodOrErgDistanceStaysForATrainingProvider() throws {
        for source in [WorkoutDistanceSource.gps, .footPod, .erg] {
            let shaped = try XCTUnwrap(HealthDataShaping.session(makeWalk(source: source), sharing: .withoutAppleHealth))
            XCTAssertEqual(shaped.workoutMetadata?.distanceMeters, 3_200, "\(source)")
            XCTAssertEqual(shaped.workoutMetadata?.samples?.first?.paceSecPerKm, 600, "\(source)")
            XCTAssertEqual(shaped.aiContext?[HealthDataShaping.distanceContextKey], "3200.0", "\(source)")
        }
    }

    func testAProviderThatDoesNotTrainKeepsAPedometerDistance() throws {
        let walk = makeWalk(source: .pedometer)
        let shaped = try XCTUnwrap(HealthDataShaping.session(walk, sharing: .allData))
        XCTAssertEqual(shaped.workoutMetadata, walk.workoutMetadata)
        XCTAssertEqual(shaped.aiContext, walk.aiContext)
    }

    /// A workout saved before the source was kept, of a sport the pedometer
    /// measures and with no GPS track, may hold the pedometer's distance.
    func testAnOldWorkoutWithoutATrackIsTreatedAsThePedometers() throws {
        let shaped = try XCTUnwrap(HealthDataShaping.session(makeWalk(source: nil), sharing: .withoutAppleHealth))
        XCTAssertNil(shaped.workoutMetadata?.distanceMeters)
        XCTAssertNil(shaped.workoutMetadata?.samples?.first?.paceSecPerKm)
    }

    func testAnOldWorkoutWithATrackOrOfASportWithoutStepsKeepsItsDistance() throws {
        var outdoor = makeWalk(source: nil)
        outdoor.workoutMetadata?.gpsPolyline = Data("track".utf8)
        let ride = makeWalk(source: nil, sport: .indoorBike)
        for session in [outdoor, ride] {
            let shaped = try XCTUnwrap(HealthDataShaping.session(session, sharing: .withoutAppleHealth))
            XCTAssertEqual(shaped.workoutMetadata?.distanceMeters, 3_200)
        }
    }

    /// A rebuilt workout's rows do not say which sensor led, so its
    /// distance may be the pedometer's even with a track.
    func testARebuiltWorkoutWithAnUnknownSourceIsTreatedAsThePedometers() throws {
        var rebuilt = makeWalk(source: nil)
        rebuilt.workoutMetadata?.gpsPolyline = Data("track".utf8)
        rebuilt.workoutMetadata?.recoveredAt = Date()
        let shaped = try XCTUnwrap(HealthDataShaping.session(rebuilt, sharing: .withoutAppleHealth))
        XCTAssertNil(shaped.workoutMetadata?.distanceMeters)
    }

    // MARK: - iCloud

    /// The pedometer's distance, each row's distance and pace and the
    /// figures measured from them stay off iCloud, and the source travels;
    /// this device's copies come back on pull.
    func testAPedometerDistanceStaysOffICloudAndComesBack() throws {
        let local = makeWalk(source: .pedometer)
        var merged = CloudSessionPayload.uploadable(local)
        let uploaded = try XCTUnwrap(merged.workoutMetadata)
        XCTAssertNil(uploaded.distanceMeters)
        XCTAssertEqual(uploaded.distanceSource, .pedometer)
        XCTAssertEqual(uploaded.samples?.compactMap(\.distanceMeters), [])
        XCTAssertEqual(uploaded.samples?.compactMap(\.paceSecPerKm), [])
        XCTAssertNil(uploaded.analysisSnapshot?.strideLengthMeters)
        XCTAssertNil(merged.aiContext?[HealthDataShaping.distanceContextKey])

        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.distanceMeters, 3_200)
        XCTAssertEqual(merged.workoutMetadata?.samples, local.workoutMetadata?.samples)
        XCTAssertEqual(merged.workoutMetadata?.analysisSnapshot?.strideLengthMeters, 1.4)
        XCTAssertEqual(merged.aiContext, local.aiContext)
    }

    /// A GPS distance and the rows the pedometer did not measure travel.
    func testAGPSDistanceTravelsToICloud() {
        let uploaded = CloudSessionPayload.uploadable(makeWalk(source: .gps, pedometerOffsets: [0]))
        XCTAssertEqual(uploaded.workoutMetadata?.distanceMeters, 3_200)
        XCTAssertEqual(uploaded.workoutMetadata?.samples?.map(\.distanceMeters), [nil, 2, 4])
    }

    func testADistanceAppleHealthSuppliedStaysOffICloudAndComesBack() {
        let local = makeWalk(source: .appleHealth)
        var merged = CloudSessionPayload.uploadable(local)
        XCTAssertNil(merged.workoutMetadata?.distanceMeters)
        XCTAssertEqual(merged.workoutMetadata?.distanceSource, .appleHealth)
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.distanceMeters, 3_200)
        XCTAssertEqual(merged.workoutMetadata?.distanceSource, .appleHealth)
    }

    /// A copy saved by a build that does not know the source keeps this
    /// device's, unless it carries another distance.
    func testACopyWithoutTheSourceKeepsThisDevicesOnlyForTheSameDistance() {
        let local = makeWalk(source: .gps)
        var sameDistance = local
        sameDistance.workoutMetadata?.distanceSource = nil
        CloudSessionPayload.restoringLocalOnlyFields(into: &sameDistance, from: local)
        XCTAssertEqual(sameDistance.workoutMetadata?.distanceSource, .gps)

        var otherDistance = sameDistance
        otherDistance.workoutMetadata?.distanceSource = nil
        otherDistance.workoutMetadata?.distanceMeters = 2_000
        CloudSessionPayload.restoringLocalOnlyFields(into: &otherDistance, from: local)
        XCTAssertNil(otherDistance.workoutMetadata?.distanceSource)
    }

    /// A copy without the source or a distance, trimmed on another device,
    /// gets neither this device's untrimmed distance nor its source.
    func testATrimmedCopyWithoutTheSourceGetsNoSourceWithoutADistance() {
        let local = makeWalk(source: .appleHealth)
        var trimmed = local
        trimmed.workoutMetadata?.distanceSource = nil
        trimmed.workoutMetadata?.distanceMeters = nil
        trimmed.endDate = trimmed.startDate.addingTimeInterval(600)
        CloudSessionPayload.restoringLocalOnlyFields(into: &trimmed, from: local)
        XCTAssertNil(trimmed.workoutMetadata?.distanceMeters)
        XCTAssertNil(trimmed.workoutMetadata?.distanceSource)
    }

    // MARK: - A rebuilt workout

    func testARebuildMarksTheGPSAndTheAppleHealthDistance() {
        var computed = WorkoutMetadata(sport: .run)
        computed.distanceMeters = 1_200
        let fromTrack = WorkoutRecoveryService.buildMetadata(
            sport: .run, computed: computed, baroSamples: [], liveSamples: [], reason: .appCrashed, overrideDistanceMeters: nil
        )
        let fromHealth = WorkoutRecoveryService.buildMetadata(
            sport: .run, computed: computed, baroSamples: [], liveSamples: [], reason: .appCrashed, overrideDistanceMeters: 4_800
        )
        XCTAssertEqual(fromTrack.distanceSource, .gps)
        XCTAssertEqual(fromHealth.distanceSource, .appleHealth)
    }

    /// A trim of a workout whose distance was Apple Health's keeps it so: its
    /// stored route may be an Apple Watch workout's. One whose was GPS stays
    /// GPS.
    func testARebuiltTrackKeepsTheArchivedAppleHealthMark() {
        let overrides = WorkoutRecoveryService.Overrides(
            strapRRPoints: nil, rrPoints: nil, track: nil, autoTrim: false, distanceMeters: nil, discardBackupsOnAccept: false, endSec: nil
        )
        for (archivedSource, expected) in [(WorkoutDistanceSource.appleHealth, WorkoutDistanceSource.appleHealth), (.gps, .gps)] {
            var metadata = WorkoutMetadata(sport: .walk)
            metadata.distanceSource = .gps
            var archived = HRVSession(startDate: Date(timeIntervalSince1970: 1_800_000_000), sessionType: .workout)
            archived.workoutMetadata = WorkoutMetadata(sport: .walk)
            archived.workoutMetadata?.distanceSource = archivedSource
            WorkoutRecoveryService.markAppleHealthTrackDistance(in: &metadata, overrides: overrides, archived: archived)
            XCTAssertEqual(metadata.distanceSource, expected)
        }
    }

    /// The rows carry the distance shown each second, not which sensor led.
    func testADistanceCountedFromTheRowsHasNoKnownSource() {
        var metadata = WorkoutMetadata(sport: .treadmill)
        metadata.distanceMeters = 0
        metadata.distanceSource = .gps
        metadata.samples = [WorkoutSample(offsetSec: 0, distanceMeters: 10), WorkoutSample(offsetSec: 1, distanceMeters: 2_000)]
        WorkoutRecoveryService.applySampleDerivedFields(to: &metadata, activeSeconds: 600, ftp: nil)
        XCTAssertEqual(metadata.distanceMeters, 2_000)
        XCTAssertNil(metadata.distanceSource)
    }

    func testABackfilledDistanceKeepsItsSource() {
        var fresh = WorkoutMetadata(sport: .run)
        fresh.distanceMeters = 0
        var existing = WorkoutMetadata(sport: .run)
        existing.distanceMeters = 5_400
        existing.distanceSource = .footPod
        WorkoutRecoveryService.backfillRouteFields(into: &fresh, from: existing)
        XCTAssertEqual(fresh.distanceSource, .footPod)
    }

    // MARK: - The live workout

    /// The speed is the pedometer's when its own window measured it, or the
    /// screen's distance while the pedometer led it.
    func testTheLivePaceNamesThePedometerOnlyWhenItMeasuredIt() {
        var pace = LivePaceEstimator()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for second in 0 ... 12 {
            pace.update(LivePaceEstimator.Reading(
                now: start.addingTimeInterval(Double(second)), distanceMeters: Double(second) * 3, pedometerMeters: Double(second) * 3
            ))
        }
        XCTAssertEqual(pace.source, .pedometer, "the premise: the pedometer measured the speed")
        XCTAssertTrue(pace.measuredByPedometer(leadingDistance: .gps))
        XCTAssertFalse(LivePaceEstimator().measuredByPedometer(leadingDistance: .pedometer), "no speed, nothing measured")
        let sources = LiveDistanceSources(current: .gps, pace: pace, rowsIncludePedometer: false)
        XCTAssertTrue(sources.paceFromPedometer)
        XCTAssertFalse(sources.distanceFromPedometer)
    }

    /// While a workout records, a training provider is not given the
    /// distance, pace or split paces the pedometer measured, in the live
    /// snapshot or its rows; a provider that does not train is.
    func testThePedometersLiveDistanceAndPaceAreWithheldFromATrainingProvider() throws {
        let broker = Self.liveBroker(sources: Self.allPedometer)
        let shaped = try XCTUnwrap(LiveWorkoutFeed(broker, sharing: .withoutAppleHealth) { UserSettings() }.snapshot())
        XCTAssertEqual(shaped.distanceMeters, 0)
        XCTAssertNil(shaped.currentPaceSecPerKm)
        XCTAssertNil(shaped.currentSpeedMS)
        XCTAssertNil(shaped.gradeAdjustedPaceSecPerKm)
        XCTAssertNil(shaped.currentMETs, "the METs banded from the pedometer's pace reached a training provider")
        XCTAssertEqual(shaped.recentSplitPaces, [])
        XCTAssertNil(shaped.reverseSplitDeltaSecPerKm)
        XCTAssertEqual(shaped.pedometerReadingsWithheld, true)
        let rows = LiveWorkoutFeed(broker, sharing: .withoutAppleHealth) { UserSettings() }.samples()
        XCTAssertEqual(rows.map(\.distanceMeters), [Self.gpsRowMeters, nil], "only the pedometer's row loses its distance")
        XCTAssertEqual(rows.map(\.paceSecPerKm), [Self.livePace, nil])
        XCTAssertEqual(rows.map(\.mets), [Self.liveMETs, nil], "only the pedometer's row loses its METs")

        let whole = try XCTUnwrap(LiveWorkoutFeed(broker, sharing: .allData) { UserSettings() }.snapshot())
        XCTAssertEqual(whole.distanceMeters, Self.liveMeters)
        XCTAssertEqual(whole.currentMETs, Self.liveMETs)
        XCTAssertEqual(LiveWorkoutFeed(broker, sharing: .allData) { UserSettings() }.samples().compactMap(\.distanceMeters).count, 2)
    }

    /// A GPS distance and pace stay for a training provider.
    func testAGPSLiveDistanceStaysForATrainingProvider() throws {
        let gps = LiveDistanceSources(current: .gps, paceFromPedometer: false, rowsIncludePedometer: false)
        let shaped = try XCTUnwrap(LiveWorkoutFeed(Self.liveBroker(sources: gps), sharing: .withoutAppleHealth) { UserSettings() }.snapshot())
        XCTAssertEqual(shaped.distanceMeters, Self.liveMeters)
        XCTAssertEqual(shaped.currentPaceSecPerKm, Self.livePace)
        XCTAssertEqual(shaped.currentMETs, Self.liveMETs)
        XCTAssertEqual(shaped.recentSplitPaces, [Self.livePace])
        XCTAssertEqual(shaped.pedometerReadingsWithheld, false)
    }

    /// A snapshot that does not say what measured its distance is read as the
    /// pedometer's.
    func testALiveSnapshotWithoutItsSourcesIsTreatedAsThePedometers() throws {
        let shaped = try XCTUnwrap(LiveWorkoutFeed(Self.liveBroker(sources: nil), sharing: .withoutAppleHealth) { UserSettings() }.snapshot())
        XCTAssertEqual(shaped.distanceMeters, 0)
        XCTAssertNil(shaped.currentPaceSecPerKm)
    }

    /// The live keys and the live record tell a training provider the
    /// pedometer's readings were not shared, and quote none of them.
    func testTheLiveKeysSayThePedometersReadingsWereNotShared() async throws {
        let dependencies = AppDependencies()
        dependencies.overrides.liveWorkoutBroker = Self.liveBroker(sources: Self.allPedometer)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiveDistance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary.
            }
        }
        let registry = AppFactResolverFactory.build(
            archive: SessionArchive(directory: directory), settings: { UserSettings() },
            services: FactServices(dependencies, sharing: .withoutAppleHealth)
        )
        for key in ["workout.live.distance_meters", "workout.live.pace_sec_per_km", "workout.live.speed_m_per_s"] {
            guard case let .missing(reason, _) = await registry.resolveAsync(key) else { return XCTFail("\(key) answered a training provider") }
            XCTAssertEqual(reason, .notSharedWithProvider, key)
        }
        let record = await registry.resolveAsync("workout.live.snapshot").toolResultJSON(asOf: Date())
        for sentinel in ["2468.75", "337.25"] {
            XCTAssertFalse(record.contains(sentinel), "the live record gave a training provider \(sentinel)")
        }
        XCTAssertTrue(record.contains(MissingReason.notSharedWithProvider.rawValue))
    }

    /// The coach's fact sheet for a training provider leaves out the
    /// pedometer's distance, pace and split paces and says so.
    func testTheCoachFactSheetLeavesOutThePedometersDistance() {
        let context = Self.coachContext()
        let heartRate = LiveHeartRateSources(currentFromWatch: false, peakFromWatch: false, averageIncludesWatch: false)
        let withheld = context.limited(to: .withoutAppleHealth, heartRate: heartRate, distance: Self.allPedometer) { Self.profile }.asFactSheet()
        for sentinel in ["distanceM=2469", "paceSecPerKm=337", "splitMinus0SecPerKm", "currentMETs="] {
            XCTAssertFalse(withheld.contains(sentinel), "the fact sheet gave a training provider \(sentinel)")
        }
        XCTAssertTrue(withheld.contains("pedometerDistanceAndPace=notSharedWithThisAssistant"))
        let whole = context.limited(to: .allData, heartRate: heartRate, distance: Self.allPedometer) { Self.profile }.asFactSheet()
        XCTAssertTrue(whole.contains("distanceM=2469"))
        XCTAssertTrue(whole.contains("paceSecPerKm=337"))
        XCTAssertTrue(whole.contains("currentMETs=9.8"))
    }

    /// The heart-rate profile a training provider's fact sheet is shaped with.
    private static var profile: LiveHeartRateProfile {
        .withoutAppleHealth(settings: UserSettings(), rows: [])
    }

    // MARK: - A route read from Apple Health

    /// An Apple Watch workout's route, the splits measured along it, the
    /// elevation measured along it and the figures the analysis took from
    /// them stay off iCloud; this device keeps its own copy on pull.
    func testARouteReadFromAppleHealthStaysOffICloudAndComesBack() throws {
        let local = makeRecoveredRoute()
        var merged = CloudSessionPayload.uploadable(local)
        let uploaded = try XCTUnwrap(merged.workoutMetadata)
        XCTAssertNil(uploaded.gpsPolyline)
        XCTAssertNil(uploaded.gpsFixTimes)
        XCTAssertNil(uploaded.gpsSegmentStarts)
        XCTAssertNil(uploaded.splits)
        XCTAssertNil(uploaded.elevationGainMeters)
        XCTAssertNil(uploaded.analysisSnapshot?.fastestSplitPaceSecPerKm)
        XCTAssertNil(uploaded.analysisSnapshot?.vamMetersPerHour)
        XCTAssertNil(uploaded.analysisSnapshot?.howYouDidNarrative)
        XCTAssertEqual(uploaded.routeFromAppleHealth, true, "the mark travels")

        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        let restored = try XCTUnwrap(merged.workoutMetadata)
        XCTAssertEqual(restored.gpsPolyline, local.workoutMetadata?.gpsPolyline)
        XCTAssertEqual(restored.gpsSegmentStarts, [2])
        XCTAssertEqual(restored.splits?.count, 1)
        XCTAssertEqual(restored.elevationGainMeters, 61)
        XCTAssertEqual(restored.elevationFromAppleHealth, true)
        XCTAssertEqual(restored.analysisSnapshot?.fastestSplitPaceSecPerKm, 301)
        XCTAssertEqual(restored.analysisSnapshot?.howYouDidNarrative, "Climbed 61 m.")
    }

    /// The phone's own route, and the barometer's elevation, travel.
    func testThePhonesOwnRouteTravels() {
        var phone = makeRecoveredRoute()
        phone.workoutMetadata?.routeFromAppleHealth = false
        phone.workoutMetadata?.elevationFromAppleHealth = false
        let uploaded = CloudSessionPayload.uploadable(phone).workoutMetadata
        XCTAssertNotNil(uploaded?.gpsPolyline)
        XCTAssertEqual(uploaded?.splits?.count, 1)
        XCTAssertEqual(uploaded?.elevationGainMeters, 61)
        XCTAssertEqual(uploaded?.analysisSnapshot?.fastestSplitPaceSecPerKm, 301)
    }

    /// A training provider is not given the route either.
    func testATrainingProviderIsNotGivenARouteReadFromAppleHealth() throws {
        let shaped = try XCTUnwrap(HealthDataShaping.session(makeRecoveredRoute(), sharing: .withoutAppleHealth))
        XCTAssertNil(shaped.workoutMetadata?.gpsPolyline)
        XCTAssertNil(shaped.workoutMetadata?.splits)
        XCTAssertNotNil(HealthDataShaping.session(makeRecoveredRoute(), sharing: .allData)?.workoutMetadata?.gpsPolyline)
    }

    /// A rebuild marks a route read from an Apple Watch workout, and the
    /// elevation measured along it without a barometer; a later rebuild from
    /// the stored route keeps the mark, and one from the phone's own track
    /// backup does not take it.
    func testARebuildMarksARouteReadFromAppleHealth() {
        let fixes = [CLLocation(latitude: 47.6, longitude: -122.3), CLLocation(latitude: 47.61, longitude: -122.3)]
        let watchRoute = Self.overrides(track: SegmentedTrack(fixes: fixes))
        var fromWatch = Self.rebuiltWithRoute()
        WorkoutRecoveryService.markAppleHealthReadings(
            in: &fromWatch, recovered: Self.recovered(fixes), overrides: watchRoute,
            prepared: WorkoutRecoveryService.Prepared(workoutRecord: nil, rrEntry: nil, existingSession: nil)
        )
        XCTAssertEqual(fromWatch.routeFromAppleHealth, true)
        XCTAssertEqual(fromWatch.elevationFromAppleHealth, true)
        XCTAssertEqual(fromWatch.distanceSource, .appleHealth)

        var archived = HRVSession(startDate: Date(timeIntervalSince1970: 1_800_000_000), sessionType: .workout)
        archived.workoutMetadata = fromWatch
        var trimmed = Self.rebuiltWithRoute()
        WorkoutRecoveryService.markAppleHealthReadings(
            in: &trimmed, recovered: Self.recovered(fixes), overrides: Self.overrides(track: nil),
            prepared: WorkoutRecoveryService.Prepared(workoutRecord: nil, rrEntry: nil, existingSession: archived)
        )
        XCTAssertEqual(trimmed.routeFromAppleHealth, true, "a trim of the stored Apple Health route lost its mark")

        var fromPhone = Self.rebuiltWithRoute()
        WorkoutRecoveryService.markAppleHealthReadings(
            in: &fromPhone, recovered: Self.recovered(fixes), overrides: Self.overrides(track: nil),
            prepared: WorkoutRecoveryService.Prepared(workoutRecord: nil, rrEntry: nil, existingSession: nil)
        )
        XCTAssertEqual(fromPhone.routeFromAppleHealth, false, "a rebuild from the phone's own track says so")

        var noRoute = WorkoutMetadata(sport: .walk)
        noRoute.recoveredAt = Date(timeIntervalSince1970: 1_800_000_000)
        WorkoutRecoveryService.markAppleHealthReadings(
            in: &noRoute, recovered: Self.recovered(fixes), overrides: Self.overrides(track: nil),
            prepared: WorkoutRecoveryService.Prepared(workoutRecord: nil, rrEntry: nil, existingSession: nil)
        )
        XCTAssertFalse(noRoute.routeMayBeFromAppleHealth, "a rebuild with no route marks it so")
        XCTAssertFalse(noRoute.elevationMayBeFromAppleHealth, "the barometer's elevation in a rebuild with no route travels")
    }

    /// A rebuilt workout saved before rebuilds recorded where their route
    /// came from may hold an Apple Watch route: it stays out of iCloud and
    /// away from a training provider. A workout never rebuilt keeps its route.
    func testAnUnmarkedRebuiltRouteIsKeptBack() throws {
        var legacy = makeRecoveredRoute()
        legacy.workoutMetadata?.routeFromAppleHealth = nil
        legacy.workoutMetadata?.elevationFromAppleHealth = nil
        legacy.workoutMetadata?.recoveredAt = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(CloudSessionPayload.uploadable(legacy).workoutMetadata?.gpsPolyline)
        let shaped = try XCTUnwrap(HealthDataShaping.session(legacy, sharing: .withoutAppleHealth))
        XCTAssertNil(shaped.workoutMetadata?.gpsPolyline)

        legacy.workoutMetadata?.recoveredAt = nil
        XCTAssertNotNil(CloudSessionPayload.uploadable(legacy).workoutMetadata?.gpsPolyline)
    }

    /// A rebuild that takes the archived route takes its mark with it.
    func testABackfilledRouteKeepsItsMark() throws {
        var fresh = WorkoutMetadata(sport: .walk)
        let existing = try XCTUnwrap(makeRecoveredRoute().workoutMetadata)
        WorkoutRecoveryService.backfillRouteFields(into: &fresh, from: existing)
        XCTAssertEqual(fresh.routeFromAppleHealth, true)
        XCTAssertEqual(fresh.elevationFromAppleHealth, true)
    }

    // MARK: - Fixtures

    private static let liveMeters = 2_468.75
    private static let livePace = 337.25
    private static let gpsRowMeters = 1_000.0
    private static let liveMETs = 9.8
    private static let allPedometer = LiveDistanceSources(current: .pedometer, paceFromPedometer: true, rowsIncludePedometer: true)

    /// A broker holding one live run whose distance and pace came from
    /// `sources`, with a GPS row and a pedometer row.
    private static func liveBroker(sources: LiveDistanceSources?) -> LiveWorkoutBroker {
        let broker = LiveWorkoutBroker()
        let rows = [
            WorkoutSample(offsetSec: 0, heartRate: 140, distanceMeters: gpsRowMeters, paceSecPerKm: livePace, mets: liveMETs),
            WorkoutSample(offsetSec: 1, heartRate: 141, distanceMeters: liveMeters, paceSecPerKm: livePace, mets: liveMETs)
        ]
        broker.registerSamplesProvider { LiveWorkoutSamples(rows: rows, wristHROffsets: [], pedometerOffsets: [1]) }
        var live = AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: 150, peakHR: 162,
            userMaxHR: 188, beatCount: 2_200, distanceMeters: liveMeters, stepCount: 2_350, cadenceStepsPerMin: nil, elevationGainMeters: 18,
            alpha1: nil, alpha1Band: "Unknown", alpha1Status: "warmup", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 84, gpsAccuracyMeters: 5, currentPaceSecPerKm: livePace, currentSpeedMS: 1000 / livePace, powerWatts: nil,
            currentMETs: liveMETs, recentSplitPaces: [livePace], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        )
        live.reverseSplitDeltaSecPerKm = -4
        live.gradeAdjustedPaceSecPerKm = livePace
        live.heartRateFromWatch = false
        live.distanceSources = sources
        broker.publish(live)
        return broker
    }

    /// The coach's context for a run at `liveMeters` and `livePace`.
    private static func coachContext() -> WorkoutAIContext {
        WorkoutAIContext(
            sport: .run, nowAt: Date(), sessionStart: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: 150, peakHR: 162,
            userMaxHR: 188, hrDriftPercent: nil, alpha1: nil, band: .unknown, alpha1FitQuality: nil, alpha1Status: .warmup(fractionReady: 0),
            distanceMeters: liveMeters, currentPaceSecPerKm: livePace, currentSpeedMS: 1000 / livePace, cadenceStepsPerMin: nil,
            powerWatts: nil, footPodActive: false, currentMETs: liveMETs, recentSplitPaces: [livePace], currentLatitude: nil, currentLongitude: nil,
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

    /// A walk rebuilt with a route read from an Apple Watch workout, the
    /// elevation measured along it, a split, and the analysis figures taken
    /// from them.
    private func makeRecoveredRoute() -> HRVSession {
        var session = makeWalk(source: .appleHealth)
        session.workoutMetadata?.gpsPolyline = Data([1, 2, 3])
        session.workoutMetadata?.gpsFixTimes = Data([4, 5, 6])
        session.workoutMetadata?.gpsSegmentStarts = [2]
        session.workoutMetadata?.splits = [Split(
            index: 1, distanceMeters: 1_000, durationSeconds: 301, averageHR: 120, averagePaceSecPerKm: 301, elevationGainMeters: 9
        )]
        session.workoutMetadata?.elevationGainMeters = 61
        session.workoutMetadata?.elevationLossMeters = 58
        session.workoutMetadata?.routeFromAppleHealth = true
        session.workoutMetadata?.elevationFromAppleHealth = true
        session.workoutMetadata?.analysisSnapshot = WorkoutAnalysisSnapshot(
            fastestSplitIndex: 1, fastestSplitPaceSecPerKm: 301, slowestSplitIndex: 1, slowestSplitPaceSecPerKm: 301,
            vamMetersPerHour: 240, strideLengthMeters: 1.4, gradeAdjustedPaceSecPerKm: 590, howYouDidNarrative: "Climbed 61 m.",
            heroNarrative: "Easy all the way."
        )
        return session
    }

    private static func overrides(track: SegmentedTrack?) -> WorkoutRecoveryService.Overrides {
        WorkoutRecoveryService.Overrides(
            strapRRPoints: nil, rrPoints: nil, track: track, autoTrim: false, distanceMeters: nil, discardBackupsOnAccept: false, endSec: nil
        )
    }

    /// Rebuilt metadata whose distance was measured along its track.
    private static func rebuiltWithRoute() -> WorkoutMetadata {
        var metadata = WorkoutMetadata(sport: .walk)
        metadata.gpsPolyline = Data([1, 2, 3])
        metadata.distanceMeters = 1_100
        metadata.distanceSource = .gps
        return metadata
    }

    /// A rebuild over `fixes` with no barometer reading.
    private static func recovered(_ fixes: [CLLocation]) -> WorkoutRecoveryService.RecoveredWorkout {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return WorkoutRecoveryService.RecoveredWorkout(
            sport: .walk, startDate: start, endDate: start.addingTimeInterval(600), durationSec: 600, pauses: PauseTimeline(),
            rrPoints: [], droppedTail: [], track: fixes, trackSegmentStarts: [], backupHealthKitHROffsets: [], backupPedometerOffsets: nil,
            liveSamples: [], baroSamples: []
        )
    }

    /// A walk whose distance came from `source`, with per-second distance and
    /// pace, an analysis snapshot with a stride and grade-adjusted pace, and
    /// an AI snapshot with distance, pace and speed.
    /// `pedometerOffsets` empty: a workout saved with its rows marked, none
    /// of them the pedometer's.
    private func makeWalk(source: WorkoutDistanceSource?, sport: Sport = .walk, pedometerOffsets: [Int]? = []) -> HRVSession {
        var metadata = WorkoutMetadata(sport: sport)
        metadata.distanceMeters = 3_200
        metadata.distanceSource = source
        metadata.pedometerOffsets = pedometerOffsets
        metadata.samples = (0 ..< 3).map { second in
            WorkoutSample(offsetSec: second, heartRate: 110, distanceMeters: Double(second) * 2, paceSecPerKm: 600, mets: 3.5)
        }
        metadata.analysisSnapshot = WorkoutAnalysisSnapshot(strideLengthMeters: 1.4, gradeAdjustedPaceSecPerKm: 590)
        var session = HRVSession(startDate: Date(timeIntervalSince1970: 1_800_000_000), sessionType: .workout)
        session.workoutMetadata = metadata
        session.aiContext = [
            "sport": "walk", HealthDataShaping.distanceContextKey: "3200.0", HealthDataShaping.paceContextKey: "600.0",
            HealthDataShaping.speedContextKey: "1.67", HealthDataShaping.gradeAdjustedPaceContextKey: "590.0",
            "current_mets": "3.50"
        ]
        return session
    }
}
