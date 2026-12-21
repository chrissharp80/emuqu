@testable import Emuqu
import XCTest

/// What the live workout's coaching gives a provider that may train on its
/// input (`HealthDataSharing.withoutAppleHealth`): only the coach cues built
/// from what Emuqu measured (`LiveCoachCue.sharedWithoutAppleHealth`), no
/// breach count of a threshold on a reading Apple Health or the motion sensor
/// supplied, and heart-rate trends worked out from the rows it may see
/// (`LiveHeartRateTrends`), in the live record and the coach's fact sheet.
@MainActor
final class LiveCoachingSharingTests: XCTestCase {
    /// The heart rate the Watch supplied, in a cue and in its rows.
    private static let watchHeartRate = 173

    // MARK: - Which readings are withheld

    /// A strap, a GPS and no route: only the cadence (the pedometer's without
    /// a foot pod), the cadence drift and whether the Watch's heart rate is
    /// arriving are withheld.
    func testOnlyTheMotionSensorsReadingsAreWithheldWhileTheStrapAndGPSMeasure() {
        XCTAssertEqual(Self.sources().withheld, [.cadence, .cadenceHistory, .watchHeartRate])
    }

    func testTheWatchesHeartRateAndThePedometersPaceAreWithheld() {
        let withheld = Self.sources(
            heartRate: LiveHeartRateSources(currentFromWatch: true, peakFromWatch: true, averageIncludesWatch: true),
            distance: LiveDistanceSources(current: .pedometer, paceFromPedometer: true, rowsIncludePedometer: true)
        ).withheld
        XCTAssertTrue(withheld.isSuperset(of: [.heartRate, .heartRateHistory, .pace, .distance, .paceHistory]), "\(withheld)")
    }

    func testABoundRouteThatDoesNotSayWhereItCameFromIsWithheld() {
        XCTAssertTrue(Self.sources(route: nil).withheld.contains(.routeAhead))
        XCTAssertTrue(Self.sources(route: true).withheld.contains(.routeAhead))
        XCTAssertFalse(Self.sources(route: false).withheld.contains(.routeAhead))
    }

    /// A threshold's breach count reads the rows as well as the current
    /// value; a metric Emuqu measures (power, α1) reads none of them.
    func testAThresholdOnHeartRateReadsTheWatchHeartRateAndOneOnPowerDoesNot() {
        XCTAssertEqual(WorkoutThreshold.Metric.heartRateBPM.readings, [.heartRate, .heartRateHistory])
        XCTAssertTrue(WorkoutThreshold.Metric.heartRateZone.readings.contains(.heartRateProfile))
        XCTAssertEqual(WorkoutThreshold.Metric.powerWatts.readings, [])
        XCTAssertEqual(WorkoutThreshold.Metric.alpha1.readings, [])
    }

    // MARK: - Coach cues

    /// A cue built from the heart rate is shared only while the heart rate
    /// is not withheld, and never when its caller does not say.
    func testACueIsSharedOnlyWhenNothingItReadWasWithheld() {
        let rule = WorkoutTriggerEngine.Rule(
            id: "hr", tier: .silent, cooldown: 0, condition: { _ in true }, message: { _ in "HR's at \(Self.watchHeartRate)" },
            reads: { _ in [.heartRate] }
        )
        let engine = WorkoutTriggerEngine(rules: [rule])
        XCTAssertEqual(engine.evaluate(context: Self.context(), withheld: { [.heartRate] }).first?.sharedWithoutAppleHealth, false)
        XCTAssertEqual(engine.evaluate(context: Self.context(), withheld: { [.pace] }).first?.sharedWithoutAppleHealth, true)
        XCTAssertEqual(
            engine.evaluate(context: Self.context()).first?.sharedWithoutAppleHealth, false,
            "a caller that does not say what is withheld shares nothing"
        )
    }

    /// The live record a training provider reads keeps the cue built from
    /// the strap and leaves out the one quoting the Watch's heart rate; a
    /// provider that does not train is given both.
    func testTheLiveRecordLeavesOutACueQuotingTheWatchesHeartRate() async {
        var live = Self.live()
        live.heartRateFromWatch = true
        live.recentCoachCues = [
            LiveCoachCue(said: "Your α1 just hit 0.70.", ruleID: "alpha1.belowAeT", saidAt: live.snapshotAt, sharedWithoutAppleHealth: true),
            LiveCoachCue(said: "HR's at \(Self.watchHeartRate), drifted 7% higher.", ruleID: "hr.driftHigh", saidAt: live.snapshotAt)
        ]
        let withheld = await Self.liveRecord(live, sharing: .withoutAppleHealth)
        XCTAssertFalse(withheld.contains("drifted 7%"), "a cue gave a training provider the Watch's heart rate")
        XCTAssertTrue(withheld.contains("just hit 0.70"))
        let whole = await Self.liveRecord(live, sharing: .allData)
        XCTAssertTrue(whole.contains("drifted 7%"))
    }

    // MARK: - Threshold breach counts

    /// How long the Watch's heart rate stayed over a line gives that heart
    /// rate back: the count is left out and says why; a power threshold's
    /// count stays.
    func testAHeartRateThresholdsBreachCountIsNotSharedWhileTheWatchMeasures() {
        let heartRate = WorkoutThreshold(metric: .heartRateBPM, condition: .greaterThan, value: 160)
        let power = WorkoutThreshold(metric: .powerWatts, condition: .greaterThan, value: 250)
        var live = Self.live()
        live.heartRateFromWatch = true
        live.activeThresholds = [heartRate, power].map(Self.snapshot)
        live.thresholdBreachSec = [heartRate.id.uuidString: 40, power.id.uuidString: 12]
        let shaped = live.withoutAppleHealthReadings(profile: .withoutAppleHealth(settings: UserSettings(), rows: []))
        XCTAssertNil(shaped.thresholdBreachSec[heartRate.id.uuidString])
        XCTAssertEqual(shaped.thresholdBreachSec[power.id.uuidString], 12)
        XCTAssertEqual(shaped.thresholdBreachWithheld, [heartRate.id.uuidString])
    }

    // MARK: - Heart-rate trends

    /// The drift the recorder worked out from the Watch's rows is replaced by
    /// the one the strap's rows give: none here, the Watch measured the end.
    func testTheLiveDriftIsWorkedOutAgainWithoutTheWatchesRows() {
        let rows = (0 ..< 1_201).map { WorkoutSample(offsetSec: $0, heartRate: $0 < 900 ? 140 : Self.watchHeartRate) }
        let samples = LiveWorkoutSamples(rows: rows, wristHROffsets: Set(900 ..< 1_201))
        XCTAssertNotNil(WorkoutLiveTrends.hrDriftPercent(samples: rows), "the premise: the whole rows drift")
        let profile = LiveHeartRateProfile.withoutAppleHealth(settings: UserSettings(), rows: samples.withoutAppleHealthReadings())
        XCTAssertNil(profile.trends.driftPercent)
        var live = Self.live()
        live.liveHRDriftPercent = 23.6
        live.projectedMinutesUntilFade = 4
        let shaped = live.withoutAppleHealthReadings(profile: profile)
        XCTAssertNil(shaped.liveHRDriftPercent)
        XCTAssertNil(shaped.projectedMinutesUntilFade)
    }

    /// With the strap's rows alone, the trends are the recorder's.
    func testTheStrapsTrendsAreKept() {
        let rows = (0 ..< 1_201).map { WorkoutSample(offsetSec: $0, heartRate: $0 < 600 ? 140 : 152, paceSecPerKm: 330) }
        let trends = LiveHeartRateTrends(rows: rows)
        XCTAssertEqual(trends.driftPercent, WorkoutLiveTrends.hrDriftPercent(samples: rows))
        XCTAssertEqual(trends.aerobicDecouplingPercent, WorkoutLiveTrends.aerobicDecouplingPercent(samples: rows))
        XCTAssertNotNil(trends.driftPercent)
    }

    /// The coach's fact sheet for a training provider carries the trends of
    /// `profile`, not the recorder's.
    func testTheCoachFactSheetCarriesTheTrendsWorkedOutWithoutTheWatch() {
        var context = Self.context()
        context.liveHRDriftPercent = 23.6
        context.aerobicDecouplingPercent = 9.4
        let sources = LiveHeartRateSources(currentFromWatch: false, peakFromWatch: false, averageIncludesWatch: true)
        let distance = LiveDistanceSources(current: .gps, paceFromPedometer: false, rowsIncludePedometer: false)
        let sheet = context.limited(to: .withoutAppleHealth, heartRate: sources, distance: distance) {
            LiveHeartRateProfile.withoutAppleHealth(settings: UserSettings(), rows: [])
        }.asFactSheet()
        XCTAssertFalse(sheet.contains("liveHRDriftPercent"), sheet)
        XCTAssertFalse(sheet.contains("aerobicDecouplingPercent"), sheet)
    }

    // MARK: - Helpers

    private static func sources(
        heartRate: LiveHeartRateSources = LiveHeartRateSources(currentFromWatch: false, peakFromWatch: false, averageIncludesWatch: false),
        distance: LiveDistanceSources = LiveDistanceSources(current: .gps, paceFromPedometer: false, rowsIncludePedometer: false),
        route: Bool? = false
    ) -> LiveReadingSources {
        LiveReadingSources(
            heartRate: heartRate, distance: distance, cadenceFromFootPod: false, heartRateProfileFromAppleHealth: false,
            routeFromAppleHealth: route, pastFiguresFromAppleHealth: false
        )
    }

    private static func snapshot(_ threshold: WorkoutThreshold) -> AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot {
        AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot(
            id: threshold.id.uuidString, metric: threshold.metric.rawValue, condition: threshold.condition.rawValue,
            value: threshold.value, debounceSec: threshold.debounceSec, cooldownSec: threshold.cooldownSec, userCue: nil
        )
    }

    /// The `get_workout_live` record `live` gives a provider with `sharing`, as JSON.
    private static func liveRecord(_ live: AssistantContext.LiveWorkoutSnapshot, sharing: HealthDataSharing) async -> String {
        let dependencies = AppDependencies()
        let broker = LiveWorkoutBroker()
        dependencies.overrides.liveWorkoutBroker = broker
        broker.publish(live)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LiveCoachingSharing-\(UUID().uuidString)", isDirectory: true)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary.
            }
        }
        let registry = AppFactResolverFactory.build(
            archive: SessionArchive(directory: directory), settings: { UserSettings() },
            services: FactServices(dependencies, sharing: sharing)
        )
        return await CompactToolRouter(registry: registry).resolveTool(name: "get_workout_live", argsJSON: "{}").toolResultJSON(asOf: Date())
    }

    private static func live() -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: watchHeartRate,
            peakHR: watchHeartRate, userMaxHR: 188, beatCount: 2_200, distanceMeters: 2_500, stepCount: 0, cadenceStepsPerMin: nil,
            elevationGainMeters: 18, alpha1: 0.70, alpha1Band: "Unknown", alpha1Status: "ok", alpha1FitQualityR2: nil, strapConnected: true,
            strapSilentSec: nil, gpsFixCount: 84, gpsAccuracyMeters: 5, currentPaceSecPerKm: 330, currentSpeedMS: 2.9, powerWatts: nil,
            currentMETs: nil, recentSplitPaces: [328, 331], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        )
    }

    private static func context() -> WorkoutAIContext {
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
