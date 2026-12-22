import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

/// Everything the assistant is told about a workout in progress: the per-tick
/// context snapshot, route topology and climbs ahead, threshold breaches,
/// split paces and current grade.
///
/// Owned by the recorder and built once. Reads the live state it is handed;
/// writes only the route's place and auto-detected match, the threshold
/// breach counts and the grade memo.
@MainActor
final class WorkoutAIContextBuilder {
    let core: RecordingCore
    let services: WorkoutServices
    let settingsProvider: @MainActor () -> UserSettings
    let lifecycle: WorkoutLifecycle
    let workoutHR: WorkoutHR
    let motion: WorkoutMotion
    let dfa: LiveDFAAnalyzer
    let routeGuidance: WorkoutRouteGuidance
    let sensors: WorkoutSensors
    let capture: WorkoutCapture
    let signals: WorkoutLiveSignals
    let coaching: WorkoutCoachingInputs
    /// The street names of the followed route's turns, looked up once per
    /// route (`RouteTurnNames`).
    let turnNames = RouteTurnNames()

    init(
        core: RecordingCore, services: WorkoutServices, settingsProvider: @escaping @MainActor () -> UserSettings,
        lifecycle: WorkoutLifecycle, workoutHR: WorkoutHR, motion: WorkoutMotion, dfa: LiveDFAAnalyzer,
        routeGuidance: WorkoutRouteGuidance, sensors: WorkoutSensors, capture: WorkoutCapture,
        signals: WorkoutLiveSignals, coaching: WorkoutCoachingInputs
    ) {
        (self.core, self.services, self.settingsProvider) = (core, services, settingsProvider)
        (self.lifecycle, self.workoutHR, self.motion, self.dfa) = (lifecycle, workoutHR, motion, dfa)
        (self.routeGuidance, self.sensors, self.capture) = (routeGuidance, sensors, capture)
        (self.signals, self.coaching) = (signals, coaching)
    }
}

extension WorkoutAIContextBuilder {
    /// The per-turn locals `buildContext` derives before assembling the snapshot.
    /// Grouped so the assembly itself stays a single readable expression.
    struct ContextInputs {
        let userMaxHR: Int
        let startDate: Date
        let loc: CLLocation?
        let heading: Double?
        let grade: Double?
        let lastSample: WorkoutSample?
        let road: RoadGeocodingService.RoadContext?
        let zones: WorkoutZoneBreakdown
    }

    private func contextInputs() -> ContextInputs {
        let loc = sensors.startedLocation?.currentLocation
        let userMaxHR = settingsProvider().effectiveMaxHR
        return ContextInputs(
            userMaxHR: userMaxHR,
            startDate: lifecycle.sessionStartDate ?? Date(),
            loc: loc,
            heading: WorkoutTicker.validCourse(loc),
            grade: computeCurrentGradePercent(),
            lastSample: capture.workoutSamples.last,
            road: services.roadGeocodingService.current,
            zones: capture.liveZoneBreakdown(userMaxHR: userMaxHR)
        )
    }

    /// The factual live-workout snapshot handed to the AI coach each turn.
    ///
    /// `userMaxHR` is the physiological ceiling (user override, else 208 − 0.7 × age,
    /// else 180). NEVER use session peakHR as the denominator for zones —
    /// that produces "Zone 5 at 100 bpm" when peak is only 105.
    ///
    /// `hrDriftPercent` is nil here: it's computed on finalize and isn't cheap
    /// to recompute live.
    ///
    /// The resolved address is mirrored in so `asFactSheet()` can
    /// emit a human-readable location. Source: RoadGeocodingService runs the
    /// throttled (25 m / 60 s) reverse-geocode and caches the latest
    /// RoadContext on `.current`.
    ///
    /// Live trend metrics (mid-workout self-comparison) all return
    /// nil before enough samples are buffered; the AI skips the corresponding
    /// line of the fact sheet rather than narrating a half-cooked number. The
    /// cross-workout baselines and today's frozen readiness are computed once at
    /// workout start (see `start()`), so the numbers match what the user saw on
    /// the dashboard ring. Days-until-fresh is the rest forecast (zero added
    /// load); steady-state TSB is the "if I do today's load every day" forecast.
    /// The live trends come from the capture's tally (`syncedLiveTrends`),
    /// read after `contextInputs` updated its zone fold.
    func buildContext(sport: Sport) -> WorkoutAIContext {
        let (inputs, trends, start) = (contextInputs(), capture.syncedLiveTrends(), coaching.startContext)
        return withGroundAhead(WorkoutAIContext(
            sport: sport, nowAt: Date(), sessionStart: inputs.startDate, elapsedSeconds: lifecycle.elapsedSeconds, heartRate: workoutHR.currentHR, peakHR: workoutHR.peakHR, userMaxHR: inputs.userMaxHR, hrDriftPercent: nil, alpha1: dfa.currentAlpha1, band: dfa.currentBand,
            alpha1FitQuality: dfa.fitQuality, alpha1Status: dfa.status, distanceMeters: motion.distanceMeters, currentPaceSecPerKm: signals.currentPaceSecPerKm, currentSpeedMS: signals.currentSpeedMS, cadenceStepsPerMin: motion.cadenceStepsPerMin, powerWatts: motion.powerWatts,
            footPodActive: motion.footPodActive, currentMETs: inputs.lastSample?.mets, recentSplitPaces: recentSplitPacesSecPerKm(), currentLatitude: inputs.loc?.coordinate.latitude, currentLongitude: inputs.loc?.coordinate.longitude, currentAltitudeMeters: inputs.loc?.altitude,
            currentHeadingDegrees: inputs.heading, gpsAccuracyMeters: sensors.startedLocation?.lastHorizontalAccuracy, elevationGainMeters: motion.elevationGainMeters, currentGradePercent: inputs.grade, upcomingClimb: computeUpcomingClimb(currentLocation: inputs.loc),
            routeTopology: computeRouteTopology(currentLocation: inputs.loc), weather: services.weatherService.current, strapConnected: core.strapLink.connectionState == .connected, strapSilentSec: signals.strapSilentSeconds(source: lifecycle.activeHRSource),
            wristHeartRateLive: services.watchConnectivityBridge.freshWristHR(now: Date()) != nil, currentRoadName: inputs.road?.road, currentLocality: inputs.road?.locality, currentAdministrativeArea: inputs.road?.administrativeArea, currentCountryCode: inputs.road?.countryCode,
            currentCompactAddress: inputs.road?.compactAddress, currentNearestCrossStreet: inputs.road?.nearestCrossStreet, currentNearestIntersection: inputs.road?.nearestIntersection, sessionAverageHR: trends.sessionAverageHR, reverseSplitDeltaSecPerKm: trends.reverseSplitDeltaSecPerKm,
            liveHRDriftPercent: trends.hrDriftPercent, recentHRSlopeBpm: trends.recentHRSlopeBpm, aerobicDecouplingPercent: trends.aerobicDecouplingPercent, cadenceDriftSpm: trends.cadenceDriftSpm,
            gradeAdjustedPaceSecPerKm: WorkoutLiveTrends.gradeAdjustedPaceSecPerKm(pace: signals.currentPaceSecPerKm, gradePercent: inputs.grade), recentSplitGradeAdjustedPaces: trends.recentSplitGradeAdjustedPaces, projectedMinutesUntilFade: trends.projectedMinutesUntilFade,
            historicalSportAvgPaceSecPerKm: start.historicalBaselines.avgPaceSecPerKm, historicalSportAvgHR: start.historicalBaselines.avgHR, historicalSportAvgAlpha1: start.historicalBaselines.avgAlpha1, historicalSportSampleCount: start.historicalBaselines.sampleCount,
            todayRecoveryScore: start.todayReadiness.recoveryScore, todayTrainingReadiness: start.todayReadiness.trainingReadiness, todayATL: start.todayReadiness.atl, todayCTL: start.todayReadiness.ctl, todayTSB: start.todayReadiness.tsb,
            projectedDaysUntilFresh: start.trainingProjection.daysUntilFresh, projectedTSBTomorrowSteadyState: start.trainingProjection.tsbTomorrowSteadyState, recoveryHoursNeeded: start.recoveryHoursNeeded, zone1Sec: inputs.zones.z1Sec, zone2Sec: inputs.zones.z2Sec,
            zone3Sec: inputs.zones.z3Sec, zone4Sec: inputs.zones.z4Sec, zone5Sec: inputs.zones.z5Sec, dominantZone: inputs.zones.dominantZone, predictedRaceTime5KSec: start.racePredictionsByDistance[5_000], predictedRaceTime10KSec: start.racePredictionsByDistance[10_000],
            predictedRaceTimeHalfSec: start.racePredictionsByDistance[21_097.5], predictedRaceTimeMarathonSec: start.racePredictionsByDistance[42_195], userUnits: UnitsPreferenceStore.current,
            targetZone: lifecycle.targetZone, activeThresholds: coaching.thresholds.thresholds, thresholdBreachSec: coaching.thresholds.breachSec
        ))
    }

    /// The climb ahead from past workouts, whether the bound route was read
    /// from Apple Health, and the threshold heart rate the hill forecast
    /// measures it against. The past figures as a provider that
    /// may train on its input sees the past workouts go beside them
    /// (`LiveHistoryFigures`).
    private func withGroundAhead(_ context: WorkoutAIContext) -> WorkoutAIContext {
        var context = context
        let (settings, start) = (settingsProvider(), coaching.startContext)
        context.historyClimbAhead = routeGuidance.places.climbAhead
        context.routeFromAppleHealth = routeGuidance.planned.map { $0.fromAppleHealth == true }
        context.thresholdHeartRate = settings.effectiveLTHR
        context.thresholdHeartRateIsUserSet = settings.hasUserLTHR
        context.historyWithoutAppleHealth = LiveHistoryFigures(
            baselines: start.historicalBaselinesWithoutAppleHealth, racePredictionsByDistance: start.racePredictionsWithoutAppleHealth,
            climbAhead: routeGuidance.places.climbAheadWithoutAppleHealth, visitsHere: routeGuidance.places.visitsHereWithoutAppleHealth
        )
        return context
    }

    func liveWeatherSnapshot() -> AssistantContext.LiveWorkoutSnapshot.WeatherSnapshot? {
        guard let w = services.weatherService.current else { return nil }
        return AssistantContext.LiveWorkoutSnapshot.WeatherSnapshot(
            temperatureC: w.temperatureC,
            apparentTemperatureC: w.apparentTemperatureC,
            windKMH: w.windKMH,
            windDirectionDegrees: w.windDirectionDegrees,
            humidityPercent: w.humidityPercent,
            conditions: w.conditions,
            observedAt: w.observedAt
        )
    }
}
