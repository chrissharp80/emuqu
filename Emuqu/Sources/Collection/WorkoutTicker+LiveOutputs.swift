// What each tick publishes: place memory, the live snapshot, the Watch's live
// state, route detection, Zwift, the environment context and the voice coach.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutTicker {
    /// Tick stage — past workouts' view of the ground ahead and of this spot,
    /// for a GPS sport. The work runs off the main actor (`LivePlaceMemory`).
    func refreshPlaceMemory(sport: Sport) {
        guard sport.usesGPS, !lifecycle.isPaused else { return }
        let location = sensors.startedLocation?.currentLocation
        routeGuidance.places.update(
            location: location, heading: Self.validCourse(location),
            sessionStart: lifecycle.sessionStartDate ?? Date(), archive: services.sessionArchive
        )
    }

    /// Tick stage — computes the live-snapshot locals and publishes to LiveWorkoutBroker (literal in `buildBrokerSnapshot`).
    ///
    /// Publish live snapshot for the AI context. When the user is in a
    /// workout and asks "what's my HR?" / "where am I?" / "why no α1?"
    /// the Assistant gets a direct answer instead of guessing. The
    /// snapshot carries wall-clock timestamps, GPS position, heading,
    /// grade, units preference, and α1 diagnostic status — every piece
    /// of state the AI might need to sound like a real coach.
    func publishLiveWorkoutSnapshot() {
        guard let sport = lifecycle.currentSession?.sport else { return }
        let loc = sensors.startedLocation?.currentLocation
        let heading = Self.validCourse(loc)
        services.liveWorkoutBroker.publish(
            buildBrokerSnapshot(
                sport: sport,
                loc: loc,
                heading: heading,
                speedMS: signals.currentSpeedMS,
                lastSample: capture.workoutSamples.last,
                strapSilent: signals.strapSilentSeconds(source: lifecycle.activeHRSource),
                liveZoneBreakdown: capture.liveZoneBreakdown(userMaxHR: settingsProvider().effectiveMaxHR)
            )
        )
    }

    /// CoreLocation reports a negative course when it has no valid reading;
    /// surface that as nil rather than as a heading of -1°.
    static func validCourse(_ loc: CLLocation?) -> Double? {
        guard let c = loc?.course, c >= 0 else { return nil }
        return c
    }

    /// Cardinal derived from GPS course so the AI can
    /// say "heading east on Maple" without having to interpret
    /// degrees. 8-point compass; 22.5° per slice centred on each
    /// cardinal so a reading of 80° still resolves to "E" and not
    /// "ENE" (we deliberately don't emit half-quadrants — the AI
    /// verbalises better with the simpler 8-point set).
    private static func cardinal(fromCourse deg: Double) -> String {
        let normalized = (deg.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        let labels = ["N", "NE", "E", "SE", "S", "SW", "W", "NW", "N"]
        return labels[Int(((normalized + 22.5) / 45.0).rounded(.down)) % 8]
    }

    /// Tick stage — the broker-snapshot struct literal; pure construction, no side effects.
    ///
    /// Resolve the geocode ONCE instead of reading
    /// `services.roadGeocodingService.current` seven times.
    ///
    /// Both this type and `RoadGeocodingService` are `@MainActor` and this
    /// function is synchronous, so all seven reads would observe the same
    /// value anyway; reading once states the snapshot's dependency on the
    /// geocoder at the top rather than seven times in an argument list.
    ///
    /// The live trends, historical baselines and readiness
    /// fields carry the same data fed to the voice path, mirrored here so
    /// chat-mode tool calls (`workout.live.snapshot`) see what voice's
    /// `asFactSheet` sees. The trends come from the tally kept as the buffer
    /// grows (`syncedLiveTrends`), read after `liveZoneBreakdown` updated it.
    private func buildBrokerSnapshot(
        sport: Sport,
        loc: CLLocation?,
        heading: Double?,
        speedMS: Double?,
        lastSample: WorkoutSample?,
        strapSilent: Double?,
        liveZoneBreakdown: WorkoutZoneBreakdown
    ) -> AssistantContext.LiveWorkoutSnapshot {
        let (road, trends) = (services.roadGeocodingService.current, capture.syncedLiveTrends())
        return withSessionState(withHeartRateSource(withGroundAhead(AssistantContext.LiveWorkoutSnapshot(
            sport: sport.displayName, snapshotAt: Date(), sessionStartAt: lifecycle.sessionStartDate ?? Date(), elapsedSeconds: lifecycle.elapsedSeconds, heartRate: workoutHR.currentHR, peakHR: workoutHR.peakHR, userMaxHR: settingsProvider().effectiveMaxHR,
            beatCount: workoutHR.beatCount, distanceMeters: motion.distanceMeters, stepCount: motion.stepCount, cadenceStepsPerMin: motion.cadenceStepsPerMin, elevationGainMeters: motion.elevationGainMeters, alpha1: dfa.currentAlpha1,
            alpha1Band: dfa.currentBand.label, alpha1Status: dfa.status.label, alpha1FitQualityR2: dfa.fitQuality, strapConnected: core.strapLink.connectionState == .connected, strapSilentSec: strapSilent, gpsFixCount: motion.liveTrack.count,
            gpsAccuracyMeters: sensors.startedLocation?.lastHorizontalAccuracy, currentPaceSecPerKm: signals.currentPaceSecPerKm, currentSpeedMS: speedMS, powerWatts: motion.powerWatts, currentMETs: lastSample?.mets, recentSplitPaces: aiContext.recentSplitPacesSecPerKm(),
            currentLatitude: loc?.coordinate.latitude, currentLongitude: loc?.coordinate.longitude, currentAltitudeMeters: loc?.altitude, currentHeadingDegrees: heading, currentHeadingCardinal: heading.map(Self.cardinal(fromCourse:)),
            currentGradePercent: aiContext.computeCurrentGradePercent(), unitsPreference: UnitsPreferenceStore.current.rawValue, targetZone: lifecycle.targetZone, recognizedRouteName: routeGuidance.planned?.name, recognizedRouteWasAutoDetected: routeGuidance.wasAutoDetected,
            recognizedRouteDirection: recognizedRouteDirectionLabel(), routeTotalDistanceMeters: routeGuidance.planned?.totalDistanceMeters, routeClimbCount: routeGuidance.planned?.climbs.count, currentRoadName: road?.road, currentLocality: road?.locality,
            currentAdministrativeArea: road?.administrativeArea, currentCountry: road?.country, currentCountryCode: road?.countryCode, currentCompactAddress: road?.compactAddress, currentNearestCrossStreet: road?.nearestCrossStreet,
            routeTopology: aiContext.liveRouteTopologySnapshot(currentLocation: loc), weather: aiContext.liveWeatherSnapshot(), reverseSplitDeltaSecPerKm: trends.reverseSplitDeltaSecPerKm,
            liveHRDriftPercent: trends.hrDriftPercent, aerobicDecouplingPercent: trends.aerobicDecouplingPercent, cadenceDriftSpm: trends.cadenceDriftSpm,
            gradeAdjustedPaceSecPerKm: liveGradeAdjustedPace(), recentSplitGradeAdjustedPaces: trends.recentSplitGradeAdjustedPaces, projectedMinutesUntilFade: trends.projectedMinutesUntilFade,
            historicalSportAvgPaceSecPerKm: coaching.startContext.historicalBaselines.avgPaceSecPerKm, historicalSportAvgHR: coaching.startContext.historicalBaselines.avgHR, historicalSportAvgAlpha1: coaching.startContext.historicalBaselines.avgAlpha1,
            historicalSportSampleCount: coaching.startContext.historicalBaselines.sampleCount, todayRecoveryScore: coaching.startContext.todayReadiness.recoveryScore, todayTrainingReadiness: coaching.startContext.todayReadiness.trainingReadiness, todayATL: coaching.startContext.todayReadiness.atl,
            todayCTL: coaching.startContext.todayReadiness.ctl, todayTSB: coaching.startContext.todayReadiness.tsb, projectedDaysUntilFresh: coaching.startContext.trainingProjection.daysUntilFresh, projectedTSBTomorrowSteadyState: coaching.startContext.trainingProjection.tsbTomorrowSteadyState,
            recoveryHoursNeeded: coaching.startContext.recoveryHoursNeeded, zone1Sec: liveZoneBreakdown.z1Sec, zone2Sec: liveZoneBreakdown.z2Sec, zone3Sec: liveZoneBreakdown.z3Sec, zone4Sec: liveZoneBreakdown.z4Sec, zone5Sec: liveZoneBreakdown.z5Sec, dominantZone: liveZoneBreakdown.dominantZone,
            predictedRaceTime5KSec: coaching.startContext.racePredictionsByDistance[5_000], predictedRaceTime10KSec: coaching.startContext.racePredictionsByDistance[10_000], predictedRaceTimeHalfSec: coaching.startContext.racePredictionsByDistance[21_097.5],
            predictedRaceTimeMarathonSec: coaching.startContext.racePredictionsByDistance[42_195], activeThresholds: activeThresholdSnapshots(), thresholdBreachSec: thresholdBreachSecByID(), intervalProgress: intervalController.liveProgressSnapshot()
        ))), sport: sport)
    }

    /// Whether the snapshot's current and peak heart rate are the Watch's
    /// wrist HR, so the workout's stored AI snapshot can keep a wrist reading
    /// out of iCloud (`CloudSessionPayload.uploadable`), and which sensor
    /// measured its distance and pace, so a provider that may train on its
    /// input is not given the pedometer's (`LiveWorkoutFeed`), and whether
    /// the bound route was read from Apple Health.
    private func withHeartRateSource(_ snapshot: AssistantContext.LiveWorkoutSnapshot) -> AssistantContext.LiveWorkoutSnapshot {
        var snapshot = snapshot
        snapshot.heartRateFromWatch = snapshot.heartRate == nil ? nil : signals.hrFromWrist
        snapshot.peakHRFromWatch = workoutHR.peakHRFromWrist
        snapshot.distanceSources = liveDistanceSources
        snapshot.routeFromAppleHealth = routeGuidance.planned.map { $0.fromAppleHealth == true }
        return snapshot
    }

    /// What past workouts say about the ground ahead and this spot, and the
    /// threshold heart rate the answers measure against. The past figures as
    /// a provider that may train on its input sees the past workouts go
    /// beside them (`LiveHistoryFigures`).
    private func withGroundAhead(_ snapshot: AssistantContext.LiveWorkoutSnapshot) -> AssistantContext.LiveWorkoutSnapshot {
        var snapshot = snapshot
        let (settings, start) = (settingsProvider(), coaching.startContext)
        snapshot.historyClimbAhead = routeGuidance.places.climbAhead
        snapshot.visitsHere = routeGuidance.places.visitsHere
        snapshot.thresholdHeartRate = settings.effectiveLTHR
        snapshot.thresholdHeartRateIsUserSet = settings.hasUserLTHR
        snapshot.historyWithoutAppleHealth = LiveHistoryFigures(
            baselines: start.historicalBaselinesWithoutAppleHealth, racePredictionsByDistance: start.racePredictionsWithoutAppleHealth,
            climbAhead: routeGuidance.places.climbAheadWithoutAppleHealth, visitsHere: routeGuidance.places.visitsHereWithoutAppleHealth
        )
        return snapshot
    }

    /// Direction is only meaningful for a route we recognised ourselves — a
    /// user-chosen route is always run in its stored direction.
    private func recognizedRouteDirectionLabel() -> String? {
        guard routeGuidance.wasAutoDetected else { return nil }
        return routeGuidance.direction == .reverse ? "reverse" : "forward"
    }

    private func liveGradeAdjustedPace() -> Double? {
        WorkoutLiveTrends.gradeAdjustedPaceSecPerKm(
            pace: signals.currentPaceSecPerKm,
            gradePercent: aiContext.computeCurrentGradePercent()
        )
    }

    private func activeThresholdSnapshots() -> [AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot] {
        coaching.thresholds.thresholds.map {
            AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot(
                id: $0.id.uuidString,
                metric: $0.metric.rawValue,
                condition: $0.condition.rawValue,
                value: $0.value,
                debounceSec: $0.debounceSec,
                cooldownSec: $0.cooldownSec,
                userCue: $0.userCue
            )
        }
    }

    private func thresholdBreachSecByID() -> [String: Int] {
        Dictionary(uniqueKeysWithValues: coaching.thresholds.breachSec.map { ($0.key.uuidString, $0.value) })
    }

    /// Tick stage — Watch live-state push (pace display + zone/pause state).
    func pushLiveStateToWatch(sport: Sport) {
        let units = UnitsPreferenceStore.current.resolved
        let pace = signals.currentPaceSecPerKm
        let paceDisplay = pace.flatMap { units.formatPace(secondsPerMeter: $0 / 1000) }
        let settings = settingsProvider()
        watchBridge.sendLiveState(WatchConnectivityBridge.LiveState(
            sport: sport, heartRate: workoutHR.currentHR, peakHR: workoutHR.peakHR, userMaxHR: settings.effectiveMaxHR,
            totals: WatchConnectivityBridge.LiveTotals(
                elapsedSec: lifecycle.elapsedSeconds, distanceMeters: motion.distanceMeters,
                elevationGainMeters: motion.elevationGainMeters
            ),
            paceDisplay: paceDisplay, alpha1: dfa.currentAlpha1, band: dfa.currentBand.localizedLabel,
            cadenceSpm: motion.cadenceStepsPerMin, targetZone: lifecycle.targetZone, unitsPreference: units.rawValue,
            isRecording: true, isPaused: lifecycle.isPaused, autoPaused: lifecycle.autoPaused,
            paceSecPerKm: pace, alpha1Status: dfa.status
        ))
    }

    /// Tick stage — one-shot auto route detection gate.
    func attemptRouteDetectionIfEligible(sport: Sport) {
        // Auto-detect a familiar route once we've covered enough
        // ground for shape comparison to mean something. Only fires
        // when the user didn't already pick a route — a manual GPX
        // pick always wins — and stops once one is bound. Between
        // attempts `attemptAutoRouteDetection` returns at once until the
        // track reaches `routeGuidance.nextDetectionAtMeters`.
        if routeGuidance.planned == nil, sport.usesGPS {
            aiContext.attemptAutoRouteDetection(sport: sport)
        }
    }

    /// Tick stage — live HR + power push to the Zwift BLE broadcaster.
    /// The setting is read each tick, so a broadcast whose setting went off
    /// any way (the Settings switch, an iCloud settings restore) stops here.
    func pushZwiftBroadcasterUpdate() {
        // Push live HR + power to the Zwift broadcaster (no-op when
        // user hasn't enabled it). One source of truth for both the
        // app's own analysis and any indoor-trainer game pairing.
        let allowed = BroadcasterDisclosure.allowsBroadcast(settingEnabled: settingsProvider().enableZwiftBroadcast)
        guard services.zwiftPeripheralBroadcaster.stopUnlessAllowed(allowed) else { return }
        services.zwiftPeripheralBroadcaster.update(
            heartRate: workoutHR.currentHR,
            powerWatts: motion.powerWatts
        )
    }

    /// Tick stage — weather + reverse-geocode refresh, each only when
    /// something will use it.
    ///
    /// Weather feeds the AI coach and, for outdoor sports, the snapshot saved
    /// with the workout that heat tracking reads, so it refreshes when the
    /// assistant is on or heat tracking is on for a GPS sport. Road context is
    /// read only by the AI coach, so it refreshes only with the assistant on.
    /// With neither in use the services stay idle (no allocations, no
    /// network); on a cold cellular start the geocoding pipeline (tile search
    /// + CLGeocoder + cross-street MKLocalSearch chain) would otherwise show
    /// up as a slow workout start.
    ///
    /// Weather is internally throttled (30-min cache); the first call after
    /// location lock fetches, later calls no-op until TTL. Reverse-geocoding
    /// turns current GPS into a road / locality / country tuple so the AI
    /// coach can say "you're on Elm Street" instead of reading raw lat/lon —
    /// internally rate-limited (>15 m movement OR >60 s elapsed gates each
    /// lookup), and pre-warmed at app launch, so per-tick calls are cheap
    /// after the first one.
    func refreshEnvironmentContextIfNeeded(sport: Sport) {
        let settings = settingsProvider()
        let location = sensors.startedLocation?.currentLocation
        if settings.enableAIAssistant || (settings.heatTrackingEnabled && sport.usesGPS) {
            services.weatherService.refreshIfNeeded(for: location)
        }
        guard settings.enableAIAssistant else { return }
        services.roadGeocodingService.refreshIfNeeded(for: location)
    }

    /// Tick stage — builds the AI context snapshot and lets the voice coach evaluate triggers.
    func tickVoiceCoach(sport: Sport) {
        // Build a factual context snapshot and let the voice coach decide
        // whether any trigger rules fire. The coach enforces cooldowns
        // and mute/quiet-mode internally. Where this second's readings came
        // from is read only when a rule fires, to mark its cue.
        let context = aiContext.buildContext(sport: sport)
        voiceCoach.tick(context: context) {
            context.readingSources(heartRate: liveHeartRateSources, distance: liveDistanceSources, settings: settingsProvider()).withheld
        }
    }

    /// Which live heart-rate figures the Apple Watch supplied this second.
    var liveHeartRateSources: LiveHeartRateSources {
        LiveHeartRateSources(
            currentFromWatch: signals.hrFromWrist, peakFromWatch: workoutHR.peakHRFromWrist,
            averageIncludesWatch: !capture.wristHROffsets.isEmpty
        )
    }
}
