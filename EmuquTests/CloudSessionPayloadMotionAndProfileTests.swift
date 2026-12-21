@testable import Emuqu
import XCTest

/// What the iPhone's motion sensor read, and the figures worked out from a
/// profile value Apple Health filled in, as the workout recorded it when it
/// worked them out, stay off iCloud (`CloudSessionPayload.uploadable`): a
/// device that holds the session puts its own copies back on pull
/// (`restoringLocalOnlyFields`), and a copy trimmed on another device, or one
/// this device never held, leaves them empty.
@MainActor
final class CloudSessionPayloadMotionAndProfileTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Motion readings

    func testTheMotionReadingsStayOffICloud() throws {
        let uploaded = CloudSessionPayload.uploadable(makeRun())
        let metadata = try XCTUnwrap(uploaded.workoutMetadata)
        XCTAssertEqual(metadata.samples?.compactMap(\.cadenceStepsPerMin), [], "the cadence was uploaded")
        XCTAssertNil(metadata.samples?[1].distanceMeters, "the pedometer's row distance was uploaded")
        XCTAssertNil(metadata.samples?[1].paceSecPerKm)
        XCTAssertEqual(metadata.samples?[0].distanceMeters, 5, "a GPS row lost its distance")
        XCTAssertEqual(metadata.sensorTrace?.barometer, [], "the barometer trace was uploaded")
        XCTAssertEqual(metadata.sensorTrace?.fixes.count, 1, "the GPS fixes were dropped")
        XCTAssertEqual(metadata.pedometerOffsets, [1], "the marks travel")
        XCTAssertNil(uploaded.aiContext?[HealthDataShaping.stepCountContextKey])
        XCTAssertNil(uploaded.aiContext?[HealthDataShaping.cadenceContextKey])
        XCTAssertEqual(uploaded.aiContext?["sport"], "run")
    }

    func testThisDevicesMotionReadingsComeBackOnPull() {
        let local = makeRun(maxHeartRateFromAppleHealth: false, bodyWeightFromAppleHealth: false)
        var merged = CloudSessionPayload.uploadable(local)
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.samples, local.workoutMetadata?.samples)
        XCTAssertEqual(merged.workoutMetadata?.sensorTrace, local.workoutMetadata?.sensorTrace)
        XCTAssertEqual(merged.aiContext, local.aiContext)
    }

    /// A copy trimmed on another device gets none of the untrimmed rows'
    /// motion readings, nor this device's barometer trace or figures.
    func testATrimmedCopyKeepsItsMotionReadingsAndFiguresEmpty() {
        let local = makeRun()
        var trimmed = CloudSessionPayload.uploadable(local)
        trimmed.endDate = local.endDate?.addingTimeInterval(-60)
        CloudSessionPayload.restoringLocalOnlyFields(into: &trimmed, from: local)
        XCTAssertEqual(trimmed.workoutMetadata?.samples?.compactMap(\.cadenceStepsPerMin), [])
        XCTAssertNil(trimmed.workoutMetadata?.samples?[1].distanceMeters)
        XCTAssertEqual(trimmed.workoutMetadata?.sensorTrace?.barometer, [])
        XCTAssertNil(trimmed.workoutMetadata?.analysisSnapshot?.hrZoneSeconds)
        XCTAssertNil(trimmed.workoutMetadata?.activeKilocalories)
    }

    /// A device that never held the session keeps what came, and nothing is
    /// filled in where the upload left a field out.
    func testACopyWithNoLocalSessionStaysEmpty() {
        let uploaded = CloudSessionPayload.uploadable(makeRun())
        XCTAssertEqual(uploaded.workoutMetadata?.samples?.compactMap(\.cadenceStepsPerMin), [])
        XCTAssertNil(uploaded.workoutMetadata?.analysisSnapshot?.hrZoneSeconds)
        XCTAssertNil(uploaded.workoutMetadata?.analysisSnapshot?.estimatedTotalCalories)
        XCTAssertNil(uploaded.aiContext?[HealthDataShaping.maxHeartRateContextKey])
    }

    // MARK: - Figures worked out from the profile

    func testAFigureRestsOnAppleHealthOnlyWhenAppleHealthFilledWhatItIsWorkedOutFrom() {
        var settings = UserSettings()
        settings.birthday = Date(timeIntervalSince1970: 0)
        settings.bodyWeightKg = 82
        XCTAssertEqual(CloudSessionPayload.ProfileFromAppleHealth(settings), .init(maxHeartRate: false, bodyWeight: false))

        settings.profileFieldsFromHealth = [.birthday, .bodyWeight]
        XCTAssertEqual(CloudSessionPayload.ProfileFromAppleHealth(settings), .init(maxHeartRate: true, bodyWeight: true))

        settings.maxHR = 190
        XCTAssertFalse(CloudSessionPayload.ProfileFromAppleHealth(settings).maxHeartRate, "a max the user entered rests on no age")
        XCTAssertEqual(CloudSessionPayload.ProfileFromAppleHealth.assumed, .init(maxHeartRate: true, bodyWeight: true))
    }

    func testTheProfileFiguresStayOffICloudOnlyWhenTheWorkoutRecordedThemOnAppleHealth() throws {
        let ageOnly = CloudSessionPayload.uploadable(
            makeRun(maxHeartRateFromAppleHealth: true, bodyWeightFromAppleHealth: false, pedometerOffsets: [])
        )
        let snapshot = try XCTUnwrap(ageOnly.workoutMetadata?.analysisSnapshot)
        XCTAssertNil(ageOnly.aiContext?[HealthDataShaping.maxHeartRateContextKey])
        XCTAssertNil(snapshot.hrZoneSeconds)
        XCTAssertNil(snapshot.dominantHRZone)
        XCTAssertEqual(snapshot.estimatedTotalCalories, 420)
        XCTAssertEqual(ageOnly.workoutMetadata?.activeKilocalories, 420)

        let weightOnly = CloudSessionPayload.uploadable(makeRun(maxHeartRateFromAppleHealth: false, bodyWeightFromAppleHealth: true))
        XCTAssertEqual(weightOnly.aiContext?[HealthDataShaping.maxHeartRateContextKey], "185")
        XCTAssertEqual(weightOnly.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, [60, 120, 300, 90, 30])
        XCTAssertNil(weightOnly.workoutMetadata?.activeKilocalories)
        XCTAssertNil(weightOnly.workoutMetadata?.analysisSnapshot?.estimatedTotalCalories)
        XCTAssertNil(weightOnly.workoutMetadata?.analysisSnapshot?.calorieRatePerHour)
    }

    /// A workout saved before the record was kept is judged by nothing
    /// today's settings say: every figure that could rest on Apple Health
    /// stays off, and comes back from this device's copy.
    func testAWorkoutSavedWithoutTheRecordLeavesEveryProfileFigureOff() throws {
        let local = makeRun()
        let uploaded = CloudSessionPayload.uploadable(local)
        let snapshot = try XCTUnwrap(uploaded.workoutMetadata?.analysisSnapshot)
        XCTAssertNil(uploaded.aiContext?[HealthDataShaping.maxHeartRateContextKey])
        XCTAssertNil(snapshot.hrZoneSeconds)
        XCTAssertNil(snapshot.estimatedTotalCalories)
        XCTAssertNil(uploaded.workoutMetadata?.activeKilocalories)
        var merged = uploaded
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.analysisSnapshot, local.workoutMetadata?.analysisSnapshot)
        XCTAssertEqual(merged.workoutMetadata?.activeKilocalories, 420)
    }

    /// The record is what travels, so a device that pulls the copy judges it
    /// the same way.
    func testTheRecordTravelsWithTheWorkout() {
        let uploaded = CloudSessionPayload.uploadable(makeRun(maxHeartRateFromAppleHealth: true, bodyWeightFromAppleHealth: false))
        XCTAssertEqual(uploaded.workoutMetadata?.maxHeartRateFromAppleHealth, true)
        XCTAssertEqual(uploaded.workoutMetadata?.bodyWeightFromAppleHealth, false)
        XCTAssertEqual(CloudSessionPayload.ProfileFromAppleHealth(recordedOn: nil), .assumed)
    }

    /// Zone times binned from rows whose heart rate came from Apple Watch
    /// give that heart rate back, whatever the max they were binned at.
    func testZoneTimesBinnedFromAppleWatchHeartRateStayOffICloud() throws {
        var local = makeRun(maxHeartRateFromAppleHealth: false, bodyWeightFromAppleHealth: false, pedometerOffsets: [])
        local.workoutMetadata?.healthKitHROffsets = [1]
        let uploaded = CloudSessionPayload.uploadable(local)
        let snapshot = try XCTUnwrap(uploaded.workoutMetadata?.analysisSnapshot)
        XCTAssertNil(snapshot.hrZoneSeconds)
        XCTAssertNil(snapshot.dominantHRZone)
        XCTAssertNil(snapshot.dominantHRZonePercent)
        XCTAssertEqual(snapshot.estimatedTotalCalories, 420, "the calories rest on no heart rate")
        XCTAssertEqual(uploaded.aiContext?[HealthDataShaping.maxHeartRateContextKey], "185")

        let strapOnly = CloudSessionPayload.uploadable(makeRun(maxHeartRateFromAppleHealth: false, bodyWeightFromAppleHealth: false))
        XCTAssertEqual(strapOnly.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, [60, 120, 300, 90, 30])

        var merged = uploaded
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.analysisSnapshot?.hrZoneSeconds, [60, 120, 300, 90, 30])
    }

    /// Calories are METs at a weight, and a row's METs are banded from its
    /// pace: with a row the pedometer may have measured, the energy stays off
    /// whatever the weight, and comes back from this device's copy.
    func testTheEnergyStaysOffICloudWhenARowsMETsMayComeFromThePedometer() {
        let local = makeRun(maxHeartRateFromAppleHealth: false, bodyWeightFromAppleHealth: false)
        let uploaded = CloudSessionPayload.uploadable(local)
        XCTAssertNil(uploaded.workoutMetadata?.activeKilocalories)
        XCTAssertNil(uploaded.workoutMetadata?.analysisSnapshot?.estimatedTotalCalories)
        XCTAssertNil(uploaded.workoutMetadata?.samples?[1].mets, "the pedometer row's METs were uploaded")
        XCTAssertEqual(uploaded.workoutMetadata?.samples?[0].mets, 9, "a GPS row lost its METs")
        var merged = uploaded
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.activeKilocalories, 420)
        XCTAssertEqual(merged.workoutMetadata?.samples, local.workoutMetadata?.samples)
    }

    // MARK: - Recording the profile figures

    /// At save the record follows the settings the figures were worked out
    /// from.
    func testTheSaveRecordsWhichFiguresRestOnAppleHealth() {
        var settings = UserSettings()
        settings.birthday = Date(timeIntervalSince1970: 0)
        settings.bodyWeightKg = 82
        settings.profileFieldsFromHealth = [.birthday]
        var metadata = WorkoutMetadata(sport: .run)
        metadata.recordProfileFigures(of: settings)
        XCTAssertEqual(metadata.maxHeartRateFromAppleHealth, true)
        XCTAssertEqual(metadata.bodyWeightFromAppleHealth, false)
    }

    /// A rebuild at a max or weight resting on Apple Health marks the
    /// figures; one at the user's own keeps a mark already set, since the AI
    /// snapshot's max from save is not rebuilt; an unrecorded workout stays
    /// unrecorded; saved energy keeps the calories off the settings weight.
    func testARebuildOnlyAddsToTheRecord() {
        var metadata = WorkoutMetadata(sport: .run)
        metadata.maxHeartRateFromAppleHealth = false
        metadata.bodyWeightFromAppleHealth = false
        metadata.noteProfileFiguresRebuilt(with: .init(maxHeartRate: true, bodyWeight: true))
        XCTAssertEqual(metadata.maxHeartRateFromAppleHealth, true)
        XCTAssertEqual(metadata.bodyWeightFromAppleHealth, true)
        metadata.noteProfileFiguresRebuilt(with: .init(maxHeartRate: false, bodyWeight: false))
        XCTAssertEqual(metadata.maxHeartRateFromAppleHealth, true)

        var saved = WorkoutMetadata(sport: .run)
        saved.bodyWeightFromAppleHealth = false
        saved.activeKilocalories = 300
        saved.noteProfileFiguresRebuilt(with: .init(maxHeartRate: false, bodyWeight: true))
        XCTAssertEqual(saved.bodyWeightFromAppleHealth, false, "the calories are the saved energy, not the settings weight's")

        var legacy = WorkoutMetadata(sport: .run)
        legacy.noteProfileFiguresRebuilt(with: .init(maxHeartRate: false, bodyWeight: false))
        XCTAssertNil(legacy.maxHeartRateFromAppleHealth)
        XCTAssertNil(legacy.bodyWeightFromAppleHealth)
    }

    /// A rebuild that takes the archived copy's AI snapshot and energy takes
    /// its record too, an unrecorded one included.
    func testARebuildCarriesTheArchivedRecord() {
        var rebuilt = WorkoutMetadata(sport: .run)
        rebuilt.maxHeartRateFromAppleHealth = false
        rebuilt.bodyWeightFromAppleHealth = false
        var archived = WorkoutMetadata(sport: .run)
        archived.maxHeartRateFromAppleHealth = true
        rebuilt.carryProfileMarks(from: archived)
        XCTAssertEqual(rebuilt.maxHeartRateFromAppleHealth, true)
        XCTAssertNil(rebuilt.bodyWeightFromAppleHealth, "the archived copy did not record its energy's weight")
    }

    func testThisDevicesProfileFiguresComeBackOnPull() {
        let local = makeRun()
        var merged = CloudSessionPayload.uploadable(local)
        CloudSessionPayload.restoringLocalOnlyFields(into: &merged, from: local)
        XCTAssertEqual(merged.workoutMetadata?.analysisSnapshot, local.workoutMetadata?.analysisSnapshot)
        XCTAssertEqual(merged.workoutMetadata?.activeKilocalories, 420)
        XCTAssertEqual(merged.aiContext?[HealthDataShaping.maxHeartRateContextKey], "185")
    }

    // MARK: - Fixture

    /// A GPS run whose second row the pedometer measured, with the phone's
    /// cadence on every row, a barometer trace, and zone times, a max heart
    /// rate and an energy worked out from the profile, recorded as resting on
    /// Apple Health or not as given (nil: saved without the record).
    private func makeRun(
        maxHeartRateFromAppleHealth: Bool? = nil, bodyWeightFromAppleHealth: Bool? = nil, pedometerOffsets: [Int] = [1]
    ) -> HRVSession {
        var metadata = WorkoutMetadata(sport: .run)
        metadata.maxHeartRateFromAppleHealth = maxHeartRateFromAppleHealth
        metadata.bodyWeightFromAppleHealth = bodyWeightFromAppleHealth
        metadata.distanceMeters = 3_000
        metadata.distanceSource = .gps
        metadata.gpsPolyline = Data([1, 2, 3])
        metadata.pedometerOffsets = pedometerOffsets
        metadata.samples = [
            WorkoutSample(offsetSec: 0, heartRate: 140, distanceMeters: 5, paceSecPerKm: 330, cadenceStepsPerMin: 168, mets: 9),
            WorkoutSample(offsetSec: 1, heartRate: 142, distanceMeters: 8, paceSecPerKm: 345, cadenceStepsPerMin: 170, mets: 8.5)
        ]
        metadata.sensorTrace = WorkoutSensorTrace(
            barometer: [.init(seconds: 1, meters: 2)],
            fixes: [.init(seconds: 1, latitude: 47.6, longitude: -122.3, horizontalAccuracy: 5, speed: 3, speedAccuracy: 0.2)]
        )
        metadata.activeKilocalories = 420
        metadata.analysisSnapshot = WorkoutAnalysisSnapshot(
            hrZoneSeconds: [60, 120, 300, 90, 30], dominantHRZone: 3, dominantHRZonePercent: 50, movingTimeSec: 600,
            calorieRatePerHour: 2_520, estimatedTotalCalories: 420
        )
        var session = HRVSession(startDate: start, sessionType: .workout)
        session.endDate = start.addingTimeInterval(600)
        session.workoutMetadata = metadata
        session.aiContext = [
            "sport": "run", HealthDataShaping.stepCountContextKey: "1700", HealthDataShaping.cadenceContextKey: "169.0",
            HealthDataShaping.maxHeartRateContextKey: "185", HealthDataShaping.paceFromPedometerContextKey: "false"
        ]
        return session
    }
}
