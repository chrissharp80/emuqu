import Foundation

// MARK: - What a provider that may train on its input is given

/// The one vocabulary a provider-bound input is shaped through
/// (`HealthDataSharing`). Each function returns its input whole under
/// `.allData`; under `.withoutAppleHealth` it returns the input without what
/// Apple Health or the iPhone's motion sensor supplied. What Emuqu measured
/// itself (strap beats, GPS) and what it computed (scores, load, elevation
/// gain) stays, as it does in the iCloud upload (`CloudSessionPayload`),
/// which leaves out the same readings.
enum HealthDataShaping {
    /// The AI snapshot's (`HRVSession.aiContext`) key for the pedometer's
    /// step count (`WorkoutSessionLifecycle.buildAiContextSnapshot`).
    static let stepCountContextKey = "step_count"
    /// The AI snapshot's key for the cadence, the pedometer's unless a foot
    /// pod measured it, which the snapshot does not tell apart.
    static let cadenceContextKey = "cadence_spm"
    /// Keys of a workout's AI snapshot that hold a Core Motion reading.
    static let motionContextKeys: Set<String> = [stepCountContextKey, cadenceContextKey]
    /// The AI snapshot's keys for the live distance, pace, speed and
    /// grade-adjusted pace, the pedometer's when it measured the workout's
    /// distance.
    static let distanceContextKey = "distance_meters"
    static let paceContextKey = "current_pace_sec_per_km"
    static let speedContextKey = "current_speed_m_per_s"
    static let gradeAdjustedPaceContextKey = "grade_adjusted_pace_sec_per_km"
    /// The AI snapshot's key for the METs at Stop, banded from the pace
    /// (`WorkoutSessionLifecycle.estimateMETs`).
    static let metsContextKey = "current_mets"
    /// Keys of a workout's AI snapshot that hold the distance or a pace
    /// measured from it, and the METs banded from that pace.
    static let distanceAndPaceContextKeys: Set<String> = [
        distanceContextKey, paceContextKey, speedContextKey, gradeAdjustedPaceContextKey, metsContextKey
    ]
    /// Keys of a workout's AI snapshot that hold a pace or speed measured
    /// from the distance, and the METs banded from that pace.
    static let paceContextKeys: Set<String> = [paceContextKey, speedContextKey, gradeAdjustedPaceContextKey, metsContextKey]
    /// The AI snapshot's record of whether the pace at Stop was measured from
    /// the pedometer's distance (`LiveDistanceSources.paceFromPedometer`):
    /// "true" or "false"; absent on a snapshot saved before it was kept.
    static let paceFromPedometerContextKey = "pace_from_pedometer"
    /// The AI snapshot's key for the max heart rate at Stop, set by formula
    /// from the age when the user entered none.
    static let maxHeartRateContextKey = "user_max_hr"
    /// The AI snapshot's keys for the heart-rate drift and the aerobic
    /// decoupling at Stop, worked out from every row's heart rate, and for
    /// the decoupling every row's pace too.
    static let heartRateDriftContextKey = "hr_drift_percent"
    static let aerobicDecouplingContextKey = "aerobic_decoupling_percent"
    static let trendContextKeys: Set<String> = [heartRateDriftContextKey, aerobicDecouplingContextKey]

    /// `session` as `sharing` allows: whole; or nil for a session Apple
    /// Health supplied whole (`CloudSessionPayload.isHealthKitSourced`), and
    /// any other without its Apple Health and motion readings, and with the
    /// figures worked out from the user's profile (`withProfileFigures`)
    /// recomputed from `settings` without what Apple Health filled, or left
    /// out when no settings are given.
    static func session(_ session: HRVSession, sharing: HealthDataSharing, settings: UserSettings? = nil) -> HRVSession? {
        guard sharing.withholdsAppleHealth else { return session }
        guard !CloudSessionPayload.isHealthKitSourced(session) else { return nil }
        let shaped = CloudSessionPayload.withoutAppleHealthOrMotionReadings(session)
        return withProfileFigures(shaped, settings: settings.map { Self.settings($0, sharing: sharing) })
    }

    /// The session without what the iPhone's motion sensor read: the
    /// per-second cadence (the pedometer's, or a foot pod's, which the rows
    /// do not tell apart), the raw barometer trace, and the step count and
    /// cadence in the AI snapshot. Each per-second row whose distance or pace
    /// the pedometer may have measured (`WorkoutMetadata.pedometerRows`)
    /// loses both, and so does the AI snapshot's pace, speed and
    /// grade-adjusted pace at Stop unless it records a pace measured
    /// otherwise. When the pedometer may have measured the saved distance
    /// (`WorkoutMetadata.distanceMayBeFromPedometer`), the distance goes too,
    /// with every figure measured from it: the grade-adjusted pace and stride
    /// length, and the AI snapshot's distance. The splits are cut along the
    /// GPS track and stay with it. The AI snapshot's drift and decoupling at
    /// Stop go when a row may carry the Watch's heart rate or the
    /// pedometer's pace (`withheldTrendKeys`). The elevation figures Emuqu
    /// computed from the barometer stay: they measure the terrain. The METs
    /// banded from a pace the pedometer may have measured go with it.
    static func withoutMotionReadings(_ session: HRVSession) -> HRVSession {
        var shaped = session
        shaped.workoutMetadata = session.workoutMetadata.map(workoutWithoutMotionReadings)
        let withheldKeys = withheldContextKeys(of: session)
        shaped.aiContext = session.aiContext?.filter { !withheldKeys.contains($0.key) }
        return shaped
    }

    /// The settings without the profile values filled from Apple Health
    /// (`UserSettings.profileFieldsFromHealth`), as the iCloud backup leaves
    /// them out.
    static func settings(_ settings: UserSettings, sharing: HealthDataSharing) -> UserSettings {
        sharing.withholdsAppleHealth ? settings.withoutHealthFilledProfile() : settings
    }

    /// The saved-route library without the routes read from an Apple Watch
    /// workout in Apple Health, or saved without saying where they came from
    /// (`SavedRoute.mayBeFromAppleHealth`).
    static func savedRoutes(_ routes: [SavedRoute], sharing: HealthDataSharing) -> [SavedRoute] {
        guard sharing.withholdsAppleHealth else { return routes }
        return routes.filter { !$0.mayBeFromAppleHealth }
    }

    /// The training context without Apple Health's VO2max and its list of
    /// recent workouts; the load figures stay.
    static func trainingContext(_ context: TrainingContext?, sharing: HealthDataSharing) -> TrainingContext? {
        guard sharing.withholdsAppleHealth else { return context }
        return context?.withHealthReadings(vo2Max: nil, recentWorkouts: nil)
    }

    /// The training metrics without Apple Health's workout lists and VO2max;
    /// the load figures Emuqu computed stay.
    static func trainingMetrics(_ metrics: TrainingMetrics?, sharing: HealthDataSharing) -> TrainingMetrics? {
        guard sharing.withholdsAppleHealth else { return metrics }
        return metrics?.withoutAppleHealthReadings()
    }

    /// The AI snapshot keys a provider that may train on its input is not
    /// given: the motion readings; the distance and its paces when the
    /// pedometer may have measured the saved distance; the paces when the
    /// pedometer counted and the snapshot does not record the pace at Stop
    /// as measured otherwise; and the trends worked out from the rows when a
    /// row may carry what it is not given (`withheldTrendKeys`).
    private static func withheldContextKeys(of session: HRVSession) -> Set<String> {
        let trendKeys = withheldTrendKeys(of: session)
        guard let metadata = session.workoutMetadata else { return motionContextKeys.union(trendKeys) }
        if metadata.distanceMayBeFromPedometer { return motionContextKeys.union(distanceAndPaceContextKeys).union(trendKeys) }
        let paceMeasuredOtherwise = session.aiContext?[paceFromPedometerContextKey] == String(false)
        guard metadata.pedometerMayHaveCounted, !paceMeasuredOtherwise else { return motionContextKeys.union(trendKeys) }
        return motionContextKeys.union(paceContextKeys).union(trendKeys)
    }

    /// The trend keys a provider that may train on its input is not given:
    /// the drift and the decoupling when a row's heart rate came from Apple
    /// Health (`CloudSessionPayload.appleHealthHROffsets`), and the
    /// decoupling when a row's pace may be the pedometer's
    /// (`WorkoutMetadata.pedometerRows`). Both without per-second rows to
    /// tell.
    private static func withheldTrendKeys(of session: HRVSession) -> Set<String> {
        guard let metadata = session.workoutMetadata, metadata.samples != nil else { return trendContextKeys }
        if !CloudSessionPayload.appleHealthHROffsets(session).isEmpty { return trendContextKeys }
        return metadata.pedometerRows.isEmpty ? [] : [aerobicDecouplingContextKey]
    }

    private static func workoutWithoutMotionReadings(_ metadata: WorkoutMetadata) -> WorkoutMetadata {
        var shaped = metadata
        let pedometerRows = metadata.pedometerRows
        shaped.samples = metadata.samples?.map { row in
            let shown = row.withoutCadence()
            return pedometerRows.contains(row.offsetSec) ? shown.withoutDistanceAndPace() : shown
        }
        shaped.sensorTrace = metadata.sensorTrace.flatMap(traceWithoutBarometer)
        guard metadata.distanceMayBeFromPedometer else { return shaped }
        shaped.distanceMeters = nil
        shaped.analysisSnapshot = metadata.analysisSnapshot?.withoutDistancePace()
        return shaped
    }

    /// The GPS fixes of a trace, or nil when it held only barometer readings.
    private static func traceWithoutBarometer(_ trace: WorkoutSensorTrace) -> WorkoutSensorTrace? {
        var shaped = trace
        shaped.barometer = []
        return shaped.isEmpty ? nil : shaped
    }
}

// MARK: - Figures worked out from the user's profile

extension HealthDataShaping {
    /// The workout with the figures that give back a profile value Apple
    /// Health may have filled worked out again from `settings`, settings
    /// already without what Apple Health filled, or left out without them:
    /// the time in each heart-rate zone, the dominant zone and the AI
    /// snapshot's max heart rate (binned at a max set by formula from the
    /// age, 208 − 0.7 × age, when the user entered none, so a birthday from
    /// Apple Health could be read back from them), from the rows this
    /// provider may see; and the active energy, worked out at the body weight
    /// in effect, which Apple Health may have supplied
    /// (`WorkoutEnergyWriteBack`). A workout saved without its energy keeps
    /// none, and its snapshot's calories are its samples' at the settings
    /// weight, as its readers work it out (`WorkoutEnergy.activeKilocalories(of:settingsWeightKg:)`).
    /// Every workout's figures are worked out again, whether or not it
    /// recorded that a figure rested on Apple Health
    /// (`WorkoutMetadata.maxHeartRateFromAppleHealth`,
    /// `bodyWeightFromAppleHealth`): the new figures come only from these
    /// settings and the rows left after the Apple Health readings, so none
    /// gives back a value Apple Health filled. The energy is left out when a
    /// row's METs may be banded from the pedometer's pace (`pedometerRows`).
    static func withProfileFigures(_ session: HRVSession, settings: UserSettings?) -> HRVSession {
        guard var metadata = session.workoutMetadata else { return session }
        let maxHR = settings?.effectiveMaxHR
        let zones = maxHR.map { WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: metadata.samples ?? [], userMaxHR: $0) }
        let weightSettings = metadata.pedometerRows.isEmpty ? settings : nil
        let energy = weightSettings.flatMap { activeEnergy(of: metadata, bodyWeightKg: $0.effectiveBodyWeightKg) }
        if metadata.activeKilocalories != nil { metadata.activeKilocalories = energy }
        let snapshot = metadata.analysisSnapshot?.withHeartRateZones(zones ?? .withheld)
        if let energy {
            metadata.analysisSnapshot = snapshot?.withActiveEnergy(energy)
        } else {
            metadata.analysisSnapshot = snapshot?.withoutCalories()
        }
        var shaped = session
        shaped.workoutMetadata = metadata
        if shaped.aiContext?[maxHeartRateContextKey] != nil {
            shaped.aiContext?[maxHeartRateContextKey] = maxHR.map { String($0) }
        }
        return shaped
    }

    /// The workout's active energy at `bodyWeightKg`: as it is saved, with
    /// the climb, when it was saved with one; else its samples' alone.
    private static func activeEnergy(of metadata: WorkoutMetadata, bodyWeightKg: Double) -> Double? {
        guard metadata.activeKilocalories != nil else {
            return WorkoutEnergy.activeKilocalories(samples: metadata.samples ?? [], bodyWeightKg: bodyWeightKg)
        }
        return WorkoutEnergy.savedKilocalories(of: metadata, bodyWeightKg: bodyWeightKg)
    }
}

// MARK: - Copies without one reading

extension WorkoutSample {
    /// This row with its cadence removed and every other field kept.
    func withoutCadence() -> WorkoutSample {
        WorkoutSample(
            offsetSec: offsetSec, heartRate: heartRate, distanceMeters: distanceMeters, paceSecPerKm: paceSecPerKm,
            cadenceStepsPerMin: nil, altitudeMeters: altitudeMeters, alpha1: alpha1, mets: mets, powerWatts: powerWatts
        )
    }

    /// This row with its distance, its pace and the METs banded from that
    /// pace (`METLookup`) removed and every other field kept.
    func withoutDistanceAndPace() -> WorkoutSample {
        WorkoutSample(
            offsetSec: offsetSec, heartRate: heartRate, distanceMeters: nil, paceSecPerKm: nil,
            cadenceStepsPerMin: cadenceStepsPerMin, altitudeMeters: altitudeMeters, alpha1: alpha1, mets: nil,
            powerWatts: powerWatts
        )
    }
}

extension TrainingMetrics {
    /// These metrics without the workouts and VO2max read from Apple Health.
    func withoutAppleHealthReadings() -> TrainingMetrics {
        TrainingMetrics(
            atl: atl, ctl: ctl, tsb: tsb, dailyTrimp: dailyTrimp, todayTrimp: todayTrimp,
            todayWorkouts: [], recentWorkouts: []
        )
    }
}

extension SessionArchiveEntry {
    /// This entry without the sleep figures the index mirrors from Apple
    /// Health: the wake time, the segment count and the stage minutes of the
    /// sleep snapshot, and the nocturnal dip, which is computed against Apple
    /// Health's daytime resting heart rate (the iCloud upload leaves it out
    /// too). Every other field is kept.
    func withoutAppleHealthReadings() -> SessionArchiveEntry {
        var copy = SessionArchiveEntry(
            sessionId: sessionId, date: date, endDate: endDate, fileHash: fileHash, filePath: filePath,
            recoveryScore: recoveryScore, meanRMSSD: meanRMSSD, meanHR: meanHR, stressIndex: stressIndex,
            meanSDNN: meanSDNN, tags: tags, notes: notes, sessionType: sessionType, linkedSessionIds: linkedSessionIds,
            hrvDataQuality: hrvDataQuality, modifiedAt: modifiedAt, healthKitSourced: healthKitSourced
        )
        copy.sourceSchemaVersion = sourceSchemaVersion
        return copy
    }
}
