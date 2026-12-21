@testable import Emuqu
import HealthKit
import XCTest

/// Unit tests for the pure `HeatAcclimation` model. These pin the model to
/// the physiology literature it cites: induction reaching ~75% by day 7 and
/// ~94% by day 14, decay of ~30% over two weeks, humidity-aware heat
/// scoring, and a zero cold-start. No UI / persistence / I/O touched.
final class HeatAcclimationTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let anchor = Date(timeIntervalSince1970: 1_700_000_000)

    private func date(_ offsetDays: Int) -> Date {
        anchor.addingTimeInterval(TimeInterval(offsetDays) * day)
    }

    // MARK: - WBGT / heat stress

    func testWBGTRisesWithHumidityAtFixedTemperature() {
        let dry = HeatAcclimation.wbgtEstimate(tempC: 30, relativeHumidity: 30)
        let humid = HeatAcclimation.wbgtEstimate(tempC: 30, relativeHumidity: 80)
        XCTAssertGreaterThan(humid, dry, "Humidity must raise heat stress at the same air temperature")
    }

    func testWBGTReferenceValueInRange() {
        // 35 °C / 50% RH is an extreme day. The BoM simplified SHADE-WBGT
        // proxy reads high at high vapour pressure (no wind/globe terms),
        // landing it in the mid-30s °C — conservative by design. This pins
        // the formula so a future refactor can't silently change it.
        let wbgt = HeatAcclimation.wbgtEstimate(tempC: 35, relativeHumidity: 50)
        XCTAssertEqual(wbgt, 34.8, accuracy: 0.5)
    }

    func testWBGTGradientAcrossTrainingConditions() {
        // The severity span should keep a useful gradient: a hot-humid day is
        // a strong-but-not-saturated stimulus, an extreme day is at the
        // ceiling. Bounds follow the severitySpanC = 12 calibration (a
        // session saturates at WBGT ≈ 31, so a
        // 30 °C/55 % day — WBGT ≈ 30 — scores ~0.92, just under the cap).
        let warm = HeatAcclimation.sessionStimulus(
            .init(tempC: 30, relativeHumidity: 55, durationMinutes: 60)
        )
        let extreme = HeatAcclimation.sessionStimulus(
            .init(tempC: 35, relativeHumidity: 50, durationMinutes: 60)
        )
        XCTAssertGreaterThan(warm, 0.4)
        XCTAssertLessThan(warm, 0.95, "A hot-humid day should be strong but not yet a fully saturated stimulus")
        XCTAssertGreaterThanOrEqual(extreme, 0.95, "An extreme day should be a near-maximal stimulus")
        XCTAssertGreaterThan(extreme, warm, "Hotter must score higher")
    }

    func testCoolDryDayIsNotAStimulus() {
        // 16 °C / 40% RH — below the WBGT threshold, no adaptation signal.
        let s = HeatAcclimation.sessionStimulus(
            .init(tempC: 16, relativeHumidity: 40, durationMinutes: 60)
        )
        XCTAssertEqual(s, 0, accuracy: 1e-9)
    }

    func testHotLongSessionIsFullStimulus() {
        let s = HeatAcclimation.sessionStimulus(
            .init(tempC: 34, relativeHumidity: 65, durationMinutes: 60)
        )
        XCTAssertEqual(s, 1.0, accuracy: 1e-6, "A long, very hot session should be a maximal stimulus")
    }

    func testTooBriefSessionDoesNotCount() {
        let s = HeatAcclimation.sessionStimulus(
            .init(tempC: 34, relativeHumidity: 65, durationMinutes: 5)
        )
        XCTAssertEqual(s, 0, accuracy: 1e-9, "A 5-minute exposure is below the minimum stimulus duration")
    }

    func testDailyStimulusSaturatesAtOne() {
        let exposures = Array(
            repeating: HeatAcclimation.Exposure(tempC: 34, relativeHumidity: 65, durationMinutes: 60),
            count: 3
        )
        XCTAssertEqual(HeatAcclimation.dailyStimulus(exposures), 1.0, accuracy: 1e-9)
    }

    // MARK: - Induction time-course (matches literature)

    private func levelAfterSustainedDays(_ n: Int, stimulus: Double = 1.0) -> Double {
        let days = (0..<n).map { HeatAcclimation.DayInput(date: date($0), stimulus: stimulus) }
        return HeatAcclimation.replay(days).last?.level ?? 0
    }

    func testColdStartIsZero() {
        XCTAssertEqual(HeatAcclimation.replay([]).count, 0)
        // First-ever day with no heat: stays at zero.
        let restOnly = HeatAcclimation.replay([.init(date: date(0), stimulus: 0)])
        XCTAssertEqual(restOnly.first?.level ?? -1, 0, accuracy: 1e-9)
    }

    func testInductionReachesAboutSeventyFivePercentByDaySeven() {
        let l = levelAfterSustainedDays(7)
        XCTAssertEqual(l, 75, accuracy: 4, "HR-dominated adaptation is ~complete (~75%) by day 7")
    }

    func testInductionReachesAboutNinetyPercentByDayFourteen() {
        let l = levelAfterSustainedDays(14)
        XCTAssertGreaterThan(l, 90, "Full acclimatization (~14 days) should be >90%")
        XCTAssertLessThan(l, 100)
    }

    func testInductionIsMonotonicUnderSustainedHeat() {
        let days = (0..<14).map { HeatAcclimation.DayInput(date: date($0), stimulus: 1.0) }
        let samples = HeatAcclimation.replay(days)
        for (a, b) in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThan(b.level, a.level, "Level must rise every sustained-heat day")
        }
    }

    // MARK: - Decay time-course (matches literature)

    func testDecayLosesAboutThirtyPercentInTwoWeeks() throws {
        // Acclimate for 14 days, then 14 days with no heat exposure.
        var days = (0..<14).map { HeatAcclimation.DayInput(date: date($0), stimulus: 1.0) }
        let acclimatedLevel = try XCTUnwrap(HeatAcclimation.replay(days).last).level
        days += (14..<28).map { HeatAcclimation.DayInput(date: date($0), stimulus: 0) }
        let afterDecay = try XCTUnwrap(HeatAcclimation.replay(days).last).level
        let fractionLost = (acclimatedLevel - afterDecay) / acclimatedLevel
        XCTAssertEqual(fractionLost, 0.30, accuracy: 0.05, "~30% of adaptation is lost after two weeks without heat")
    }

    /// The replay starts from a zero seed, so whatever level the user held
    /// before the window opened is lost. The window must be long enough that
    /// this loss is negligible: a 60-day window dropped ~22% of a level, and
    /// showed a user who acclimated just before it 0.
    func testReplayWindowMakesTheZeroSeedNegligible() throws {
        let window = HeatConstants.replayLookbackDays
        var days = (0..<14).map { HeatAcclimation.DayInput(date: date($0), stimulus: 1.0) }
        let acclimatedLevel = try XCTUnwrap(HeatAcclimation.replay(days).last).level
        days += (14..<(14 + window)).map { HeatAcclimation.DayInput(date: date($0), stimulus: 0) }
        let carried = try XCTUnwrap(HeatAcclimation.replay(days).last).level
        XCTAssertLessThan(carried / acclimatedLevel, 0.02, "The zero seed must drop under 2% of a level")
    }

    func testDecayIsMonotonicWithoutHeat() {
        var days = (0..<14).map { HeatAcclimation.DayInput(date: date($0), stimulus: 1.0) }
        days += (14..<28).map { HeatAcclimation.DayInput(date: date($0), stimulus: 0) }
        let samples = HeatAcclimation.replay(days)
        let decayPhase = Array(samples.suffix(14))
        for (a, b) in zip(decayPhase, decayPhase.dropFirst()) {
            XCTAssertLessThan(b.level, a.level, "Level must fall every no-heat day")
        }
    }

    func testMildHotDayNeverLowersLevelBelowARestDay() throws {
        let hot = (0..<10).map { HeatAcclimation.DayInput(date: date($0), stimulus: 1.0) }
        let rest = try XCTUnwrap(HeatAcclimation.replay(hot + [.init(date: date(10), stimulus: 0)]).last).level
        let mild = try XCTUnwrap(HeatAcclimation.replay(hot + [.init(date: date(10), stimulus: 0.08)]).last).level
        XCTAssertGreaterThanOrEqual(mild, rest, "A mildly hot workout must not cost more acclimation than resting")
    }

    // MARK: - Bands

    func testBands() {
        XCTAssertEqual(HeatAcclimation.band(for: 10), .notAcclimated)
        XCTAssertEqual(HeatAcclimation.band(for: 40), .partial)
        XCTAssertEqual(HeatAcclimation.band(for: 70), .wellAcclimated)
        XCTAssertEqual(HeatAcclimation.band(for: 90), .fullyAcclimated)
    }

    // MARK: - Days to target

    func testDaysToTargetFromZeroIsAboutTenDays() throws {
        let n = try XCTUnwrap(
            HeatAcclimation.daysToTarget(current: 0, target: 85, assumedDailyStimulus: 1.0)
        )
        XCTAssertEqual(n, 10, "From cold, ~10 hot days to full acclimatization at a max daily stimulus")
    }

    func testDaysToTargetZeroWhenAlreadyThere() {
        XCTAssertEqual(HeatAcclimation.daysToTarget(current: 90, target: 85), 0)
    }

    func testDaysToTargetUnreachableAtWeakStimulus() {
        // A daily stimulus of 0.5 tops out at level 50, so target 85 is
        // unreachable no matter how many days.
        XCTAssertNil(HeatAcclimation.daysToTarget(current: 0, target: 85, assumedDailyStimulus: 0.5))
    }

    // MARK: - Adapted-to temperature phrasing

    func testAdaptedWBGTNilBelowFloor() {
        XCTAssertNil(HeatAcclimation.adaptedWBGT(for: 10))
    }

    func testAdaptedWBGTRisesWithLevel() throws {
        let mid = try XCTUnwrap(HeatAcclimation.adaptedWBGT(for: 50))
        let high = try XCTUnwrap(HeatAcclimation.adaptedWBGT(for: 100))
        XCTAssertGreaterThan(high, mid)
        XCTAssertEqual(
            high,
            HeatConstants.stimulusWBGTThreshold + HeatConstants.adaptedWBGTSpanC,
            accuracy: 1e-6
        )
    }

    // MARK: - Replay ordering robustness

    func testReplayIsOrderIndependentOfInputArray() throws {
        let forward = (0..<10).map { HeatAcclimation.DayInput(date: date($0), stimulus: 1.0) }
        let shuffled = forward.reversed().map { $0 }
        XCTAssertEqual(
            try XCTUnwrap(HeatAcclimation.replay(forward).last).level,
            try XCTUnwrap(HeatAcclimation.replay(shuffled).last).level,
            accuracy: 1e-9,
            "replay() sorts by date, so input order must not change the result"
        )
    }
}

/// Heat tracking stays off until the user turns it on from the card that
/// explains it.
@MainActor
final class HeatTrackingConsentTests: XCTestCase {
    func testHeatTrackingIsOffForNewAndExistingUsers() throws {
        XCTAssertFalse(UserSettings().heatTrackingEnabled, "Off for a fresh install")
        let existing = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(existing.heatTrackingEnabled, "Off for stored settings that predate the switch")
    }

    func testTurningItOnSurvivesASave() throws {
        var settings = UserSettings()
        settings.heatTrackingEnabled = true
        let decoded = try JSONDecoder().decode(UserSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.heatTrackingEnabled)
    }

    /// The assistant's heat facts must not compute it either.
    ///
    /// The archive and the settings are throwaway ones in a temporary
    /// directory, not the app host's, which other code may write while the
    /// test runs.
    func testTheAssistantPathDoesNotComputeWhileTrackingIsOff() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HeatConsent-\(UUID().uuidString)", isDirectory: true)
        defer { removeDirectory(directory) }
        let cache = heatCache(archive: SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true)), trackingOn: false, in: directory)
        let readout = await cache.currentAwaitingRefresh()

        XCTAssertNil(readout)
        XCTAssertNil(cache.lastUpdated, "The cache computed with heat tracking off")
    }

    /// The readout a provider not given Apple Health data reads is replayed
    /// from the workouts Emuqu recorded only: a hot run imported from Apple
    /// Health adds nothing, and with only that run there is no readout.
    func testTheRecordedOnlyReadoutLeavesOutAppleHealthWorkouts() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HeatRecordedOnly-\(UUID().uuidString)", isDirectory: true)
        defer { removeDirectory(directory) }
        let archive = SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true))
        let imported = hotRun(daysAgo: 2, deviceId: "healthkit-import")
        _ = try archive.archive(imported, skipSameNightMerge: true)
        let cache = heatCache(archive: archive, trackingOn: true, in: directory)

        let importedOnly = await cache.readoutFromRecordedWorkouts()
        XCTAssertNil(importedOnly, "a workout Apple Health supplied was replayed")

        _ = try archive.archive(hotRun(daysAgo: 4, deviceId: nil), skipSameNightMerge: true)
        let recorded = await cache.readoutFromRecordedWorkouts()
        XCTAssertEqual(recorded?.attributedWorkoutCount, 1)
    }

    /// A heat cache over `archive` whose tracking switch is read from
    /// settings of its own in `directory`, set to `trackingOn` and written
    /// out at once, so no settings write is still running when the test
    /// removes `directory`.
    private func heatCache(archive: SessionArchive, trackingOn: Bool, in directory: URL) -> HeatAcclimationCache {
        let settings = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        settings.settings.heatTrackingEnabled = trackingOn
        _ = settings.flushPendingWritesSynchronously()
        return HeatAcclimationCache(
            archive: archive, settingsManager: settings, training: AppDependencies.current.collection.healthKitManager.training
        )
    }

    /// An outdoor run `daysAgo` with 32 °C recorded at it, from `deviceId`.
    private func hotRun(daysAgo: Int, deviceId: String?) -> HRVSession {
        let start = Date().addingTimeInterval(-Double(daysAgo) * 86_400)
        var run = SnapshotFixtures.workoutSession(start: start)
        run.workoutMetadata?.weatherSnapshot = WorkoutWeatherSnapshot(
            temperatureC: 32, apparentTemperatureC: nil, relativeHumidityPercent: 60,
            windKMH: nil, conditions: nil, observedAt: start, backfilled: false
        )
        run.deviceProvenance = deviceId.map {
            DeviceProvenance(
                deviceId: $0, deviceModel: "Apple Health", firmwareVersion: nil,
                recordingMode: .imported, appVersion: "1", osVersion: "1", capturedAt: start
            )
        }
        return run
    }

    private func removeDirectory(_ directory: URL) {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: an archive that never wrote left no directory behind.
        }
    }
}

/// Heat load comes only from weather recorded at the time of each workout.
@MainActor
final class HeatExposureAttributionTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func weather(tempC: Double, rh: Double) -> WorkoutWeatherSnapshot {
        WorkoutWeatherSnapshot(
            temperatureC: tempC, apparentTemperatureC: nil, relativeHumidityPercent: rh,
            windKMH: nil, conditions: nil, observedAt: start, backfilled: false
        )
    }

    func testWorkoutsWithoutRecordedWeatherAreLeftOut() {
        let workouts = [
            HeatAcclimationCache.WorkoutForHeat(date: start, minutes: 60, weather: weather(tempC: 31, rh: 60)),
            HeatAcclimationCache.WorkoutForHeat(date: start.addingTimeInterval(86_400), minutes: 45, weather: nil)
        ]
        let byDay = HeatAcclimationCache.exposuresByDay(workouts, calendar: calendar)
        XCTAssertEqual(byDay.values.reduce(0) { $0 + $1.count }, 1)
        let exposure = byDay[calendar.startOfDay(for: start)]?.first
        XCTAssertEqual(exposure?.tempC, 31)
        XCTAssertEqual(exposure?.relativeHumidity, 60)
        XCTAssertEqual(exposure?.durationMinutes, 60)
    }

    func testNoRecordedWeatherMeansNoExposure() {
        let workouts = [HeatAcclimationCache.WorkoutForHeat(date: start, minutes: 60, weather: nil)]
        XCTAssertTrue(HeatAcclimationCache.exposuresByDay(workouts, calendar: calendar).isEmpty)
    }

    func testTwoWorkoutsOnOneDayShareTheDay() {
        let workouts = [
            HeatAcclimationCache.WorkoutForHeat(date: start, minutes: 30, weather: weather(tempC: 28, rh: 50)),
            HeatAcclimationCache.WorkoutForHeat(date: start.addingTimeInterval(3_600), minutes: 30, weather: weather(tempC: 30, rh: 55))
        ]
        let byDay = HeatAcclimationCache.exposuresByDay(workouts, calendar: calendar)
        XCTAssertEqual(byDay.count, 1)
        XCTAssertEqual(byDay.values.first?.count, 2)
    }

    /// Apple Watch saves temperature (°F) and humidity (a 0–1 fraction) with
    /// outdoor workouts; both are converted, and either alone is not enough.
    func testHealthKitWeatherMetadataConverts() throws {
        let metadata: [String: Any] = [
            HKMetadataKeyWeatherTemperature: HKQuantity(unit: .degreeFahrenheit(), doubleValue: 86),
            HKMetadataKeyWeatherHumidity: HKQuantity(unit: .percent(), doubleValue: 0.65)
        ]
        let snapshot = try XCTUnwrap(WorkoutWeatherSnapshot(healthKitMetadata: metadata, observedAt: start))
        XCTAssertEqual(snapshot.temperatureC, 30, accuracy: 1e-6)
        XCTAssertEqual(snapshot.relativeHumidityPercent, 65, accuracy: 1e-6)
        XCTAssertFalse(snapshot.backfilled)
        let temperatureOnly = [HKMetadataKeyWeatherTemperature: metadata[HKMetadataKeyWeatherTemperature] as Any]
        XCTAssertNil(WorkoutWeatherSnapshot(healthKitMetadata: temperatureOnly, observedAt: start))
    }
}

/// Apple Health's outdoor workouts are folded in beside the archive's, a
/// mirrored copy of an archived workout only once.
final class HeatAcclimationMergeTests: XCTestCase {
    func testMergingKeepsArchivedWorkoutsAndDropsHealthCopiesWithinHalfAnHour() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let archived = HeatAcclimationCache.WorkoutForHeat(date: base, minutes: 40, weather: nil)
        let copy = TrainingHealthQueries.HeatWorkoutInput(date: base.addingTimeInterval(600), durationMinutes: 40, weather: nil)
        let separate = TrainingHealthQueries.HeatWorkoutInput(date: base.addingTimeInterval(7200), durationMinutes: 20, weather: nil)

        XCTAssertEqual(HeatAcclimationCache.merging([], into: [archived]), [archived])
        XCTAssertEqual(
            HeatAcclimationCache.merging([copy, separate], into: [archived]),
            [archived, HeatAcclimationCache.WorkoutForHeat(date: separate.date, minutes: 20, weather: nil)]
        )
    }
}
