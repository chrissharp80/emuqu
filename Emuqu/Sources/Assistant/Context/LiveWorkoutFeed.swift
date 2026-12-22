import Foundation

/// The live workout as one provider may see it (`HealthDataSharing`): the
/// broker's snapshot and per-second rows, under `.withoutAppleHealth` without
/// the Apple Watch's wrist heart rate (read from Apple Health) and the iPhone
/// pedometer's steps, cadence, distance and the paces measured from it, with
/// the max heart rate, zones and threshold worked out from the settings that
/// provider sees and the heart-rate trends from the rows it sees
/// (`LiveHeartRateProfile`), the past figures computed from the workouts it
/// sees (`LiveHistoryFigures`), and only the coach cues and threshold breach
/// counts built from what Emuqu measured (`LiveReading`). Fact code and the
/// assistant's context read the live workout only through this, so neither
/// can skip the shaping.
struct LiveWorkoutFeed: Sendable {
    let sharing: HealthDataSharing
    private let broker: LiveWorkoutBroker
    /// The user's settings as stored; shaped here for `sharing`.
    private let settings: @Sendable () -> UserSettings

    init(_ broker: LiveWorkoutBroker, sharing: HealthDataSharing, settings: @escaping @Sendable () -> UserSettings) {
        self.broker = broker
        self.sharing = sharing
        self.settings = settings
    }

    /// The container's broker and settings.
    init(_ container: AppDependencies, sharing: HealthDataSharing) {
        self.init(container.assistant.liveWorkoutBroker, sharing: sharing) { container.app.settingsManager.settingsSnapshot }
    }

    /// Whether a workout is recording now, whatever this provider may see
    /// of it.
    var isRecording: Bool {
        broker.currentSnapshot() != nil
    }

    /// The live snapshot, or nil when no workout records or it went stale.
    func snapshot() -> AssistantContext.LiveWorkoutSnapshot? {
        guard let live = broker.currentSnapshot() else { return nil }
        guard sharing.withholdsAppleHealth else { return live }
        let liveSamples = broker.currentLiveSamples()
        let profile = LiveHeartRateProfile.withoutAppleHealth(settings: settings(), rows: liveSamples.withoutAppleHealthReadings())
        return live.withoutAppleHealthReadings(profile: profile, rowsIncludeWatchHeartRate: !liveSamples.wristHROffsets.isEmpty)
    }

    /// The recorder's per-second rows as of the last publish; empty when no
    /// workout records.
    func samples() -> [WorkoutSample] {
        guard sharing.withholdsAppleHealth else { return broker.currentSamples() }
        return broker.currentLiveSamples().withoutAppleHealthReadings()
    }
}

extension AssistantContext.LiveWorkoutSnapshot {
    /// This snapshot without what Apple Health or the iPhone's motion sensor
    /// supplied: the current and peak heart rate unless a strap measured
    /// them (a reading whose source was not recorded goes too), the
    /// pedometer's step count, the cadence and its drift, which this
    /// snapshot does not tell apart from a foot pod's, and the distance and
    /// paces the pedometer measured (`withoutPedometerDistance`), and a bound
    /// route read from Apple Health (`withoutAppleHealthRoute`). The
    /// renderers skip a zero peak and step count. The max heart rate, zones,
    /// threshold and heart-rate trends are `profile`'s, and the past figures
    /// those computed without Apple Health (`historyWithoutAppleHealth`), or
    /// none. The coach cues and threshold breach counts built from a reading
    /// that came from Apple Health or the motion sensor go too
    /// (`withoutWithheldCoaching`); `rowsIncludeWatchHeartRate` says whether a
    /// recorded second carried the Watch's wrist heart rate, and is assumed
    /// when not given.
    func withoutAppleHealthReadings(profile: LiveHeartRateProfile, rowsIncludeWatchHeartRate: Bool = true) -> Self {
        let withheld = readingSources(profile: profile, rowsIncludeWatchHeartRate: rowsIncludeWatchHeartRate).withheld
        return withoutWatchAndPedometerReadings()
            .withHeartRateProfile(profile)
            .withHistory(historyWithoutAppleHealth ?? .empty)
            .withoutWithheldCoaching(withheld)
    }

    /// Where this snapshot's readings came from, read before shaping: a heart
    /// rate or peak that does not say counts as the Watch's, a snapshot that
    /// does not say where its distance came from as the pedometer's
    /// (`LiveDistanceSources.unrecorded`), and its cadence as the
    /// pedometer's, since it does not tell a foot pod's apart.
    private func readingSources(profile: LiveHeartRateProfile, rowsIncludeWatchHeartRate: Bool) -> LiveReadingSources {
        let thresholdFromAppleHealth = thresholdHeartRate.map { $0 != profile.thresholdHeartRate } ?? false
        return LiveReadingSources(
            heartRate: LiveHeartRateSources(
                currentFromWatch: heartRateFromWatch != false, peakFromWatch: peakHRFromWatch != false,
                averageIncludesWatch: rowsIncludeWatchHeartRate
            ),
            distance: distanceSources ?? .unrecorded, cadenceFromFootPod: false,
            heartRateProfileFromAppleHealth: profile.userMaxHR != userMaxHR || thresholdFromAppleHealth,
            routeFromAppleHealth: routeFromAppleHealth,
            pastFiguresFromAppleHealth: historyWithoutAppleHealth.map { pastFiguresDiffer(from: $0) } ?? true
        )
    }

    /// Whether the past figures this snapshot carries are other than
    /// `history`'s.
    private func pastFiguresDiffer(from history: LiveHistoryFigures) -> Bool {
        historyClimbAhead != history.climbAhead || visitsHere != history.visitsHere
            || predictedRaceTime5KSec != history.raceTime5KSec || predictedRaceTime10KSec != history.raceTime10KSec
            || historicalSportAvgPaceSecPerKm != history.sportAvgPaceSecPerKm || historicalSportAvgHR != history.sportAvgHR
    }

    /// Without the coach cues not marked as built from what Emuqu measured
    /// (`LiveCoachCue.sharedWithoutAppleHealth`), and without the breach count
    /// of each threshold whose reading is `withheld` or unknown
    /// (`WorkoutThreshold.Metric.readings`); `thresholdBreachWithheld` names
    /// those thresholds, so a reader says the count was not shared rather
    /// than that the threshold holds.
    private func withoutWithheldCoaching(_ withheld: Set<LiveReading>) -> Self {
        var shaped = self
        shaped.recentCoachCues = recentCoachCues.filter(\.sharedWithoutAppleHealth)
        let hidden = activeThresholds.filter { threshold in
            let readings = WorkoutThreshold.Metric(rawValue: threshold.metric)?.readings ?? Set(LiveReading.allCases)
            return !readings.isDisjoint(with: withheld)
        }
        shaped.thresholdBreachWithheld = Set(hidden.map(\.id))
        let shown = Set(activeThresholds.map(\.id)).subtracting(shaped.thresholdBreachWithheld)
        shaped.thresholdBreachSec = thresholdBreachSec.filter { shown.contains($0.key) }
        return shaped
    }

    /// Without the Apple Watch's heart rate and peak and the pedometer's
    /// readings.
    private func withoutWatchAndPedometerReadings() -> Self {
        var shaped = self
        if heartRateFromWatch != false {
            shaped.heartRate = nil
            shaped.heartRateFromWatch = nil
        }
        if peakHRFromWatch != false {
            shaped.peakHR = 0
            shaped.peakHRFromWatch = nil
        }
        shaped.stepCount = 0
        shaped.cadenceStepsPerMin = nil
        shaped.cadenceDriftSpm = nil
        return shaped.withoutPedometerDistance().withoutAppleHealthRoute()
    }

    /// This snapshot without the bound route and what is worked out along
    /// it (its name, direction, length, climb count and topology) when the
    /// route was read from Apple Health (`routeFromAppleHealth`), or the
    /// snapshot does not say where a bound route came from.
    private func withoutAppleHealthRoute() -> Self {
        guard routeFromAppleHealth != false else { return self }
        var shaped = self
        shaped.recognizedRouteName = nil
        shaped.recognizedRouteWasAutoDetected = false
        shaped.recognizedRouteDirection = nil
        shaped.routeTotalDistanceMeters = nil
        shaped.routeClimbCount = nil
        shaped.routeTopology = nil
        return shaped
    }

    /// This snapshot without what the pedometer measured, by
    /// `distanceSources` (a snapshot that does not say is read as the
    /// pedometer's): the distance and the interval step's distance covered
    /// while it leads; the pace, speed, grade-adjusted pace and the METs
    /// banded from that pace while they are measured from it; and the split
    /// paces and the split delta once a row was. GPS, foot-pod and erg
    /// readings stay; the decoupling is worked out again with the heart-rate
    /// trends (`withHeartRateProfile`). The distance reads zero, which the
    /// renderers skip, and `pedometerReadingsWithheld` says why.
    private func withoutPedometerDistance() -> Self {
        let sources = distanceSources ?? .unrecorded
        var shaped = self
        if sources.distanceFromPedometer || sources.rowsIncludePedometer {
            shaped.intervalProgress?.stepCoveredMeters = nil
            shaped.intervalProgress?.stepRemainingMeters = nil
        }
        if sources.distanceFromPedometer { shaped.distanceMeters = 0 }
        if sources.paceFromPedometer {
            shaped.currentPaceSecPerKm = nil
            shaped.currentSpeedMS = nil
            shaped.gradeAdjustedPaceSecPerKm = nil
            shaped.currentMETs = nil
        }
        if sources.rowsIncludePedometer {
            shaped.recentSplitPaces = []
            shaped.recentSplitGradeAdjustedPaces = []
            shaped.reverseSplitDeltaSecPerKm = nil
        }
        shaped.pedometerReadingsWithheld = sources.distanceFromPedometer || sources.paceFromPedometer || sources.rowsIncludePedometer
        return shaped
    }

    /// With the max heart rate, the zones, the threshold heart rate and the
    /// heart-rate trends of `profile`.
    private func withHeartRateProfile(_ profile: LiveHeartRateProfile) -> Self {
        var shaped = self
        shaped.userMaxHR = profile.userMaxHR
        shaped.liveHRDriftPercent = profile.trends.driftPercent
        shaped.recentHRSlopeBpm = profile.trends.recentSlopeBpm
        shaped.aerobicDecouplingPercent = profile.trends.aerobicDecouplingPercent
        shaped.projectedMinutesUntilFade = profile.trends.projectedMinutesUntilFade
        (shaped.zone1Sec, shaped.zone2Sec, shaped.zone3Sec) = (profile.zones.z1Sec, profile.zones.z2Sec, profile.zones.z3Sec)
        (shaped.zone4Sec, shaped.zone5Sec, shaped.dominantZone) = (profile.zones.z4Sec, profile.zones.z5Sec, profile.zones.dominantZone)
        if thresholdHeartRate != nil {
            shaped.thresholdHeartRate = profile.thresholdHeartRate
            shaped.thresholdHeartRateIsUserSet = profile.thresholdHeartRateIsUserSet
        }
        return shaped
    }

    /// With the past figures of `history` in place of its own.
    private func withHistory(_ history: LiveHistoryFigures) -> Self {
        var shaped = self
        shaped.historicalSportAvgPaceSecPerKm = history.sportAvgPaceSecPerKm
        shaped.historicalSportAvgHR = history.sportAvgHR
        shaped.historicalSportAvgAlpha1 = history.sportAvgAlpha1
        shaped.historicalSportSampleCount = history.sportSampleCount
        (shaped.predictedRaceTime5KSec, shaped.predictedRaceTime10KSec) = (history.raceTime5KSec, history.raceTime10KSec)
        (shaped.predictedRaceTimeHalfSec, shaped.predictedRaceTimeMarathonSec) = (history.raceTimeHalfSec, history.raceTimeMarathonSec)
        (shaped.historyClimbAhead, shaped.visitsHere) = (history.climbAhead, history.visitsHere)
        return shaped
    }

    /// Which of the pedometer's readings this copy left out
    /// (`withoutPedometerDistance`); nil for a copy that left out none.
    var withheldPedometerReadings: LiveDistanceSources? {
        guard pedometerReadingsWithheld == true else { return nil }
        return distanceSources ?? .unrecorded
    }
}
