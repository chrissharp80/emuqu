import Foundation

/// Which of the live heart-rate figures the Apple Watch supplied: its wrist
/// heart rate reaches Emuqu through Apple Health, so a provider that may
/// train on its input is not given it (`HealthDataSharing`).
struct LiveHeartRateSources: Equatable, Sendable {
    /// The current reading is the wrist HR (`WorkoutLiveSignals.hrFromWrist`).
    let currentFromWatch: Bool
    /// The session peak is the wrist HR (`WorkoutHR.peakHRFromWrist`).
    let peakFromWatch: Bool
    /// Some recorded second carries the wrist HR
    /// (`WorkoutCapture.wristHROffsets`), so the session average includes it.
    let averageIncludesWatch: Bool
}

/// The heart-rate figures Emuqu derives from the user's max heart rate (the
/// max itself, the time in each zone and the threshold heart rate), worked
/// out from the settings a provider may be given, and the heart-rate trends
/// worked out from the rows it may be given. A birthday Apple Health filled
/// in sets the max by formula (208 − 0.7 × age), so a provider not given
/// Apple Health would read the age back from a max, zones or threshold
/// computed from it; it gets these instead, from the settings without that
/// birthday (`HealthDataShaping.settings`), as the rest of its turn does.
/// The recorder's trends come from every row, the Apple Watch's wrist heart
/// rate and the pedometer's paces included; it gets them worked out again
/// from its own rows (`LiveHeartRateTrends`).
struct LiveHeartRateProfile: Equatable, Sendable {
    let userMaxHR: Int
    let thresholdHeartRate: Int
    let thresholdHeartRateIsUserSet: Bool
    let zones: WorkoutZoneBreakdown
    /// None unless worked out from rows (`withoutAppleHealth`).
    var trends = LiveHeartRateTrends.none

    /// The profile a provider not given Apple Health sees: from `settings`
    /// without the profile values Apple Health filled, the zones and trends
    /// from `rows`, the per-second rows it may see (no wrist heart rate, no
    /// pace the pedometer measured).
    static func withoutAppleHealth(settings: UserSettings, rows: [WorkoutSample]) -> LiveHeartRateProfile {
        let shaped = HealthDataShaping.settings(settings, sharing: .withoutAppleHealth)
        let maxHR = shaped.effectiveMaxHR
        return LiveHeartRateProfile(
            userMaxHR: maxHR, thresholdHeartRate: shaped.effectiveLTHR, thresholdHeartRateIsUserSet: shaped.hasUserLTHR,
            zones: WorkoutZoneBreakdown.compute(samples: rows, userMaxHR: maxHR), trends: LiveHeartRateTrends(rows: rows)
        )
    }
}

/// The live trends worked out from heart rate (`WorkoutLiveTrends`): the
/// drift, the slope over the last minute and a half, the aerobic decoupling
/// (which pairs it with pace) and the minutes until the drift reaches 10 %.
struct LiveHeartRateTrends: Equatable, Sendable {
    let driftPercent: Double?
    let recentSlopeBpm: Double?
    let aerobicDecouplingPercent: Double?
    let projectedMinutesUntilFade: Double?

    /// No trends.
    static let none = LiveHeartRateTrends(driftPercent: nil, recentSlopeBpm: nil, aerobicDecouplingPercent: nil, projectedMinutesUntilFade: nil)

    init(driftPercent: Double?, recentSlopeBpm: Double?, aerobicDecouplingPercent: Double?, projectedMinutesUntilFade: Double?) {
        self.driftPercent = driftPercent
        self.recentSlopeBpm = recentSlopeBpm
        self.aerobicDecouplingPercent = aerobicDecouplingPercent
        self.projectedMinutesUntilFade = projectedMinutesUntilFade
    }

    /// The trends of `rows`, worked out as the recorder works out its own
    /// from every row.
    init(rows: [WorkoutSample]) {
        let drift = WorkoutLiveTrends.hrDriftPercent(samples: rows)
        self.init(
            driftPercent: drift, recentSlopeBpm: WorkoutLiveTrends.recentHRSlopeBpm(samples: rows),
            aerobicDecouplingPercent: WorkoutLiveTrends.aerobicDecouplingPercent(samples: rows),
            projectedMinutesUntilFade: WorkoutLiveTrends.projectedMinutesUntilFade(samples: rows, currentDriftPercent: drift)
        )
    }
}

/// What a live workout is compared with from the user's past workouts: the
/// sport's average pace, heart rate and α1, the race-time predictions, the
/// climb ahead and the past passes over the user's spot. This copy is
/// computed from the past workouts as a provider that may train on its input
/// sees them (`HealthDataShaping.session`: no workout Apple Health supplied,
/// no Apple Watch heart rate, no pedometer distance); the recorder computes
/// it beside the whole-data figures, and it stands in for them in that
/// provider's copy of the live workout.
struct LiveHistoryFigures: Codable, Equatable, Sendable {
    var sportAvgPaceSecPerKm: Double?
    var sportAvgHR: Double?
    var sportAvgAlpha1: Double?
    var sportSampleCount: Int
    /// Distance in meters to predicted total seconds (`RaceTimePrediction`).
    var racePredictionsByDistance: [Double: Double]
    var climbAhead: PlaceHistory.ClimbAhead?
    var visitsHere: PlaceHistory.Visits?

    init(
        baselines: WorkoutHistoryBaselines, racePredictionsByDistance: [Double: Double],
        climbAhead: PlaceHistory.ClimbAhead?, visitsHere: PlaceHistory.Visits?
    ) {
        sportAvgPaceSecPerKm = baselines.avgPaceSecPerKm
        sportAvgHR = baselines.avgHR
        sportAvgAlpha1 = baselines.avgAlpha1
        sportSampleCount = baselines.sampleCount
        self.racePredictionsByDistance = racePredictionsByDistance
        self.climbAhead = climbAhead
        self.visitsHere = visitsHere
    }

    /// No past figures: what a copy for a provider not given Apple Health
    /// carries when none were computed for it.
    static let empty = LiveHistoryFigures(baselines: .empty, racePredictionsByDistance: [:], climbAhead: nil, visitsHere: nil)

    var raceTime5KSec: Double? { racePredictionsByDistance[5_000] }
    var raceTime10KSec: Double? { racePredictionsByDistance[10_000] }
    var raceTimeHalfSec: Double? { racePredictionsByDistance[21_097.5] }
    var raceTimeMarathonSec: Double? { racePredictionsByDistance[42_195] }
}

extension WorkoutAIContext {
    /// This context as `sharing` allows: whole; or without the heart rate,
    /// peak and average the Apple Watch supplied, and without the cadence
    /// unless a foot pod measured it, since otherwise it is the iPhone
    /// pedometer's. The cadence drift is left out with it: it mixes both.
    /// The distance and paces the pedometer measured go too
    /// (`withoutPedometerDistance`), and so do the climb ahead and topology
    /// worked out along a bound route read from Apple Health, or one bound
    /// without saying (`routeFromAppleHealth`). The max heart rate, zones,
    /// threshold and heart-rate trends come from `profile()`, read only when
    /// withholding, and the past figures from `historyWithoutAppleHealth`.
    func limited(
        to sharing: HealthDataSharing, heartRate sources: LiveHeartRateSources, distance: LiveDistanceSources,
        profile: () -> LiveHeartRateProfile
    ) -> WorkoutAIContext {
        guard sharing.withholdsAppleHealth else { return self }
        var limited = self
        if sources.currentFromWatch { limited.heartRate = nil }
        if sources.peakFromWatch { limited.peakHR = 0 }
        if sources.averageIncludesWatch { limited.sessionAverageHR = nil }
        if !footPodActive { limited.cadenceStepsPerMin = nil }
        limited.cadenceDriftSpm = nil
        if routeFromAppleHealth != false { (limited.upcomingClimb, limited.routeTopology) = (nil, nil) }
        return limited.withoutPedometerDistance(distance).withHeartRateProfile(profile()).withHistory(historyWithoutAppleHealth ?? .empty)
    }

    /// With the max heart rate, the zones, the threshold heart rate and the
    /// heart-rate trends of `profile`.
    private func withHeartRateProfile(_ profile: LiveHeartRateProfile) -> WorkoutAIContext {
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
    private func withHistory(_ history: LiveHistoryFigures) -> WorkoutAIContext {
        var shaped = self
        shaped.historicalSportAvgPaceSecPerKm = history.sportAvgPaceSecPerKm
        shaped.historicalSportAvgHR = history.sportAvgHR
        shaped.historicalSportAvgAlpha1 = history.sportAvgAlpha1
        shaped.historicalSportSampleCount = history.sportSampleCount
        (shaped.predictedRaceTime5KSec, shaped.predictedRaceTime10KSec) = (history.raceTime5KSec, history.raceTime10KSec)
        (shaped.predictedRaceTimeHalfSec, shaped.predictedRaceTimeMarathonSec) = (history.raceTimeHalfSec, history.raceTimeMarathonSec)
        shaped.historyClimbAhead = history.climbAhead
        return shaped
    }

    /// Without what the pedometer measured, as `distance` says: the distance
    /// while it leads, the pace, speed, grade-adjusted pace and the METs
    /// banded from that pace while they are measured from it, and the split
    /// paces and split delta once a row was. The decoupling is worked out
    /// again with the heart-rate trends (`withHeartRateProfile`).
    private func withoutPedometerDistance(_ distance: LiveDistanceSources) -> WorkoutAIContext {
        var limited = self
        if distance.distanceFromPedometer { limited.distanceMeters = 0 }
        if distance.paceFromPedometer {
            limited.currentPaceSecPerKm = nil
            limited.currentSpeedMS = nil
            limited.gradeAdjustedPaceSecPerKm = nil
            limited.currentMETs = nil
        }
        if distance.rowsIncludePedometer {
            limited.recentSplitPaces = []
            limited.recentSplitGradeAdjustedPaces = []
            limited.reverseSplitDeltaSecPerKm = nil
        }
        limited.pedometerReadingsWithheld = distance.distanceFromPedometer || distance.paceFromPedometer || distance.rowsIncludePedometer
        return limited
    }
}
