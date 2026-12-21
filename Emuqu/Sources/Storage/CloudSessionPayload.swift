import Foundation

// What a session record carries to iCloud: the payload without its Apple
// Health readings, and the restore of this device's own copies of them.
// Moved out of `CloudKitSyncSupport.swift`, which holds the rest of the sync
// support types.

// MARK: - What a session carries to iCloud

/// Keeps every reading taken from Apple Health or the iPhone's motion sensor,
/// and every figure that gives one back, out of the session payloads
/// uploaded to iCloud.
///
/// Guideline 5.1.3(ii): apps "may not store personal health information in
/// iCloud." Every payload is already encrypted on the device before upload
/// (`CloudPayloadCodec`); on top of that, what Apple Health supplied stays
/// behind, not even uploaded as ciphertext. What the app measured itself (the
/// strap's RR series and its analysis) and the scores and figures it computed
/// travel; the readings it took from HealthKit do not:
///   • sessions read out of Apple Health whole (imported or rebuilt workouts,
///     Apple Watch Breathe readings) are not uploaded;
///   • the sleep snapshot, the sleep boundaries and segments, whether the
///     user adjusted them, and the analysis's sleep-segment label, which
///     quotes a segment's clock times;
///   • the vitals snapshot (respiratory rate, wrist temperature, SpO₂, sleep
///     heart-rate dip);
///   • VO2max and the list of recent workouts, in the session's training
///     snapshot and in the analysis result's copy of it;
///   • Apple Health's daytime resting heart rate the analysis compares the
///     night against (the nocturnal dip computed from it stays);
///   • the explanatory text of the score breakdown's Sleep and Vitals rows
///     and the numbers it quotes (`facts`), and the SpO₂ penalty line and
///     flag, which say that SpO₂ was below 95% (the sub-scores and the
///     composite stay);
///   • a workout's distance Apple Health supplied, and a route read from an
///     Apple Watch workout in Apple Health with the splits and, without a
///     barometer, the elevation measured along it (`withoutAppleHealthRoute`),
///     and the figures the analysis snapshot measured from them;
///   • heart-rate-recovery samples computed from Apple Watch heart rate or
///     read from HealthKit, including a strap's recovery measured from a
///     reference heart rate (at Stop, or the workout's peak) that was the
///     wrist HR (`[HRRSample].measured(from:)`);
///   • Apple Watch heart rate, decided per value rather than per workout,
///     since a strap workout falls back to the Watch's wrist HR while the
///     strap is silent (`appleHealthHROffsets`): the heart rate on each
///     per-second row filled from Apple Health, the α1 crossing's heart rate
///     and the narrative quoting it when its row is one of those, the heart
///     rate of a lap that spans one, the AI snapshot's current and peak heart
///     rate unless a strap measured them (`contextWithoutWatchHeartRate`), and
///     for a workout recorded with Apple Watch heart rate every row's and
///     split's heart rate, and the time in each heart-rate zone and the
///     dominant zone binned from rows that carried any of it;
///   • the names of the saved routes a workout followed or was estimated
///     along (`recognizedRouteName`, `extrapolationRouteName`) when the route
///     may be one read from an Apple Watch workout in Apple Health
///     (`WorkoutMetadata.recognizedRouteNameMayBeFromAppleHealth`);
///   • what the iPhone's motion sensor read (`HealthDataShaping.withoutMotionReadings`):
///     the step count and cadence in the AI snapshot, every row's cadence,
///     the distance and pace of each row the pedometer may have measured
///     (`WorkoutMetadata.pedometerRows`), the raw barometer trace, and a
///     distance the pedometer may have measured with the figures measured
///     from it;
///   • the figures worked out from a profile value Apple Health filled in
///     (`ProfileFromAppleHealth`), as the workout recorded it when they were
///     worked out (`WorkoutMetadata.maxHeartRateFromAppleHealth`,
///     `bodyWeightFromAppleHealth`), or all of them for a workout saved
///     without that record: the AI snapshot's max heart rate and the time in
///     each heart-rate zone when the max is set by formula from a birthday
///     Apple Health filled, and the active energy and calories when Apple
///     Health filled or supplied the body weight.
/// Load figures (ATL, CTL, TSB, TRIMP, hrTSS), the elevation gain computed
/// from the barometer and the other scores computed from these readings
/// travel, and so do the marks of where each reading came from.
/// A device that pulls the session re-derives the sleep and vitals snapshots
/// from its own HealthKit store (`cloudKitSnapshotBackfillNeeded`), works out
/// the zone times, max heart rate and energy again from its own settings and
/// Apple Health (`WorkoutProfileFiguresRestore`), and shows the rest as
/// unavailable. A device that already holds the session keeps its own copies
/// of these fields when a newer iCloud copy replaces it
/// (`restoringLocalOnlyFields`); any other field this device has no copy of
/// stays empty.
enum CloudSessionPayload {
    /// The device ids `ImportedWorkoutBuilder.Source.appleHealth` and
    /// `.appleHealthSamples` stamp on a session built from Apple Health data.
    static let healthKitDeviceIds: Set<String> = ["healthkit-import", "healthkit-rebuild"]

    /// The device id `WorkoutRecorder` stamps on a workout whose heart rate
    /// came from Apple Watch (`makeStartProvenance`).
    static let appleWatchDeviceId = "apple-watch"

    /// Keys of a workout's AI snapshot (`HRVSession.aiContext`) that hold a
    /// heart-rate reading, each with the key that records where it came from
    /// (`WorkoutSessionLifecycle.buildAiContextSnapshot`).
    static let heartRateSourceKeys: [String: String] = ["hr": "hr_source", "peak_hr": "peak_hr_source"]
    static var heartRateContextKeys: Set<String> { Set(heartRateSourceKeys.keys) }
    static let strapHeartRateSource = "strap"
    static let watchHeartRateSource = "apple_watch"

    /// The source value an AI snapshot records for a heart-rate reading.
    static func heartRateSource(_ fromWatch: Bool) -> String {
        fromWatch ? watchHeartRateSource : strapHeartRateSource
    }

    /// Score-breakdown rows whose explanatory text quotes HealthKit readings.
    static let healthKitFactorLabels: Set<String> = ["Sleep", "Vitals"]

    /// Whether the whole session came out of Apple Health, so none of it may
    /// be uploaded.
    static func isHealthKitSourced(_ session: HRVSession) -> Bool {
        if session.sessionType == .breathe { return true }
        guard let deviceId = session.deviceProvenance?.deviceId else { return false }
        return healthKitDeviceIds.contains(deviceId)
    }

    /// Whether the session's heart rate is Apple Watch wrist heart rate.
    static func hasAppleWatchHeartRate(_ session: HRVSession) -> Bool {
        session.deviceProvenance?.deviceId == appleWatchDeviceId
    }

    /// The `offsetSec` of every per-second row whose heart rate came from
    /// Apple Health: the rows `healthKitHROffsets` lists (the HealthKit
    /// backfill, and the Watch's wrist HR shown while a strap was silent), and
    /// for a workout recorded with Apple Watch heart rate every row with one,
    /// since a workout stored before the list existed carries none.
    static func appleHealthHROffsets(_ session: HRVSession) -> Set<Int> {
        let metadata = session.workoutMetadata
        var offsets = Set(metadata?.healthKitHROffsets ?? [])
        if hasAppleWatchHeartRate(session) {
            offsets.formUnion((metadata?.samples ?? []).lazy.filter { $0.heartRate != nil }.map(\.offsetSec))
        }
        return offsets
    }

    /// The AI snapshot with each heart-rate reading left out unless its
    /// source key says a strap measured it. A wrist reading stays on this
    /// device, and so does one stored before the source was recorded: it may
    /// be the wrist HR the display fell back to.
    static func contextWithoutWatchHeartRate(_ context: [String: String]?) -> [String: String]? {
        guard let context else { return nil }
        return context.filter { key, _ in
            guard let sourceKey = heartRateSourceKeys[key] else { return true }
            return context[sourceKey] == strapHeartRateSource
        }
    }

    /// The session as it may be uploaded: every Apple Health and motion
    /// reading removed (`withoutAppleHealthOrMotionReadings`), the figures
    /// worked out from a profile value Apple Health filled in removed
    /// (`withoutProfileFigures`, by what the workout recorded when it worked
    /// them out, `ProfileFromAppleHealth(recordedOn:)`), and the auto-window
    /// comparison, which only means something on the device where the window
    /// was picked.
    static func uploadable(_ session: HRVSession) -> HRVSession {
        let profile = ProfileFromAppleHealth(recordedOn: session.workoutMetadata)
        var payload = withoutProfileFigures(withoutAppleHealthOrMotionReadings(session), profile: profile)
        payload.autoWindowResult = nil
        payload.autoWindowScore = nil
        return payload
    }

    /// The session without what Apple Health supplied
    /// (`withoutAppleHealthReadings`) or the iPhone's motion sensor read
    /// (`HealthDataShaping.withoutMotionReadings`): the line iCloud and a
    /// provider that may train on its input share.
    static func withoutAppleHealthOrMotionReadings(_ session: HRVSession) -> HRVSession {
        HealthDataShaping.withoutMotionReadings(withoutAppleHealthReadings(session))
    }

    /// Which figures Emuqu worked out from the user's profile rest on a
    /// value Apple Health filled in, by the settings in effect: a figure does
    /// when leaving out the profile values Apple Health filled
    /// (`UserSettings.withoutHealthFilledProfile`) changes the value it was
    /// worked out from. The AI snapshot's max heart rate and the zone times
    /// rest on the max heart rate (208 − 0.7 × age from a birthday when the
    /// user entered no max), and the active energy and calories on the body
    /// weight. A workout records it as it works them out
    /// (`WorkoutMetadata+AppleHealthMarks.swift`).
    struct ProfileFromAppleHealth: Equatable, Sendable {
        let maxHeartRate: Bool
        let bodyWeight: Bool

        /// Nothing known about the settings: both are treated as resting on
        /// Apple Health.
        static let assumed = ProfileFromAppleHealth(maxHeartRate: true, bodyWeight: true)

        init(maxHeartRate: Bool, bodyWeight: Bool) {
            self.maxHeartRate = maxHeartRate
            self.bodyWeight = bodyWeight
        }

        init(_ settings: UserSettings) {
            let own = settings.withoutHealthFilledProfile()
            maxHeartRate = own.effectiveMaxHR != settings.effectiveMaxHR
            bodyWeight = own.effectiveBodyWeightKg != settings.effectiveBodyWeightKg
        }

        /// As `metadata` recorded it when the figures were worked out; a
        /// figure saved without the record, or a session that is not a
        /// workout, is treated as resting on Apple Health.
        init(recordedOn metadata: WorkoutMetadata?) {
            maxHeartRate = metadata?.maxHeartRateFromAppleHealth != false
            bodyWeight = metadata?.bodyWeightFromAppleHealth != false
        }
    }

    /// The session without the figures `profile` says rest on Apple Health:
    /// the AI snapshot's max heart rate and the analysis snapshot's zone
    /// times, dominant zone and its share; the active energy and the
    /// snapshot's calories and calorie rate, which also go when a row's METs
    /// may be banded from the pedometer's pace (`pedometerRows`). Nothing is worked out again in
    /// their place.
    static func withoutProfileFigures(_ session: HRVSession, profile: ProfileFromAppleHealth) -> HRVSession {
        var payload = session
        if profile.maxHeartRate {
            payload.aiContext?[HealthDataShaping.maxHeartRateContextKey] = nil
        }
        guard var metadata = payload.workoutMetadata else { return payload }
        if profile.maxHeartRate {
            metadata.analysisSnapshot = metadata.analysisSnapshot?.withHeartRateZones(.withheld)
        }
        if profile.bodyWeight || !metadata.pedometerRows.isEmpty {
            metadata.activeKilocalories = nil
            metadata.analysisSnapshot = metadata.analysisSnapshot?.withoutCalories()
        }
        payload.workoutMetadata = metadata
        return payload
    }

    /// The session with every reading Apple Health supplied removed: what
    /// leaves for iCloud (`uploadable`) and what a provider that may train
    /// on its input is given (`HealthDataShaping`).
    static func withoutAppleHealthReadings(_ session: HRVSession) -> HRVSession {
        let watchHR = hasAppleWatchHeartRate(session)
        let healthOffsets = appleHealthHROffsets(session)
        var payload = session
        payload.sleepSnapshot = nil
        payload.vitalsSnapshot = nil
        payload.sleepStartMs = nil
        payload.sleepEndMs = nil
        payload.sleepSegments = nil
        payload.sleepUserAdjusted = nil
        payload.trainingSnapshot = session.trainingSnapshot.map(trainingWithoutHealthKitReadings)
        payload.analysisResult = session.analysisResult.map(analysisWithoutHealthKitReadings)
        payload.scoreBreakdown = session.scoreBreakdown.map(breakdownWithoutHealthKitReadings)
        payload.workoutMetadata = session.workoutMetadata.map {
            workoutWithoutHealthKitReadings($0, healthOffsets: healthOffsets, watchHR: watchHR)
        }
        payload.aiContext = contextWithoutWatchHeartRate(session.aiContext)
        return payload
    }

    /// Put back into `merged`, a newer iCloud copy, the HealthKit readings this
    /// device holds and the upload left out. A field the iCloud copy does carry
    /// (a record written before these were stripped) is kept as it came. A
    /// workout's sensor trace and effort tags travel, but a copy saved by a
    /// build that does not know them has none, so this device's stay.
    ///
    /// The vitals snapshot's sleep HR follows the iCloud copy's analysis and
    /// quality (`HRVSession.refreshSleepHeartRate`) when that gives another
    /// sleep HR than this device's copy: a reanalysis made on the other device
    /// moves the window, and the local snapshot holds the strap heart rate of
    /// the window it replaced. An edit that left the analysis as it was (notes,
    /// tags) keeps the local snapshot as it stands.
    static func restoringLocalOnlyFields(into merged: inout HRVSession, from local: HRVSession) {
        merged.vitalsSnapshot = merged.vitalsSnapshot ?? local.vitalsSnapshot
        if merged.strapSleepHeartRate != local.strapSleepHeartRate {
            merged.refreshSleepHeartRate(replacing: local)
        }
        merged.trainingSnapshot = restoring(merged.trainingSnapshot, from: local.trainingSnapshot)
        merged.analysisResult = merged.analysisResult.map { restoring($0, from: local.analysisResult) }
        merged.scoreBreakdown = restoring(merged.scoreBreakdown, from: local.scoreBreakdown)
        merged.aiContext = restoringLocalContext(merged.aiContext, from: local.aiContext)
        if let metadata = merged.workoutMetadata {
            merged.workoutMetadata = restoring(metadata, from: local.workoutMetadata, sameSpan: merged.spansSameTime(as: local))
        }
    }

    // MARK: Stripping

    /// The recorded load figures on their recorded scale: the copy is the
    /// snapshot without its Health readings, not a rescaled one.
    private static func trainingWithoutHealthKitReadings(_ context: TrainingContext) -> TrainingContext {
        context.withHealthReadings(vo2Max: nil, recentWorkouts: nil)
    }

    private static func analysisWithoutHealthKitReadings(_ result: HRVAnalysisResult) -> HRVAnalysisResult {
        var stripped = result
        if let metrics = result.ansMetrics, metrics.daytimeRestingHR != nil || metrics.nocturnalHRDip != nil {
            stripped = result.withANSMetrics(metrics.withDaytimeRestingHR(nil, nocturnalHRDip: nil))
        }
        stripped.trainingContext = result.trainingContext.map(trainingWithoutHealthKitReadings)
        stripped.analysisSegmentLabel = nil
        return stripped
    }

    private static func breakdownWithoutHealthKitReadings(
        _ breakdown: RecoveryScoreCalculator.ScoreBreakdown
    ) -> RecoveryScoreCalculator.ScoreBreakdown {
        let factors = breakdown.factors.map { factor in
            healthKitFactorLabels.contains(factor.label) ? withDetail("", facts: nil, on: factor) : factor
        }
        return RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: breakdown.compositeScore, tier: breakdown.tier, factors: factors,
            penalties: penaltiesWithoutSpO2(breakdown), spo2PenaltyApplied: false,
            scoringVersion: breakdown.scoringVersion, scoredWith: comebackOnly(breakdown.scoredWith)
        )
    }

    /// The night's Comeback status, which only the user's own switch sets,
    /// without the age: a birthday may come from Apple Health, and a device
    /// that restores the night reads the age from the birthday as of the
    /// night (`ScoringConfiguration.frozen`).
    private static func comebackOnly(
        _ settings: RecoveryScoreCalculator.NightScoringSettings?
    ) -> RecoveryScoreCalculator.NightScoringSettings? {
        settings.map { .init(isComebackModeActive: $0.isComebackModeActive, userAge: nil) }
    }

    /// The penalty lines without the SpO₂ one. Scoring lists it first
    /// (`computeBreakdown`); a record scored before the lines were localized
    /// is matched by its English text instead.
    private static func penaltiesWithoutSpO2(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown) -> [String] {
        var lines = breakdown.penalties
        guard breakdown.spo2PenaltyApplied, !lines.isEmpty else { return lines }
        let english = lines.firstIndex { ScoreBreakdownCopy.listsEnglishSpO2Penalty([$0]) }
        lines.remove(at: english ?? lines.startIndex)
        return lines
    }

    /// `healthOffsets` lists the rows whose heart rate came from Apple Health
    /// (`appleHealthHROffsets`); the copy carries that list, so a device that
    /// receives it can put this device's heart rate back and keeps it out of
    /// its own Apple Health export.
    private static func workoutWithoutHealthKitReadings(
        _ metadata: WorkoutMetadata, healthOffsets: Set<Int>, watchHR: Bool
    ) -> WorkoutMetadata {
        var stripped = withoutAppleHealthRouteNames(withoutAppleHealthRoute(metadata))
        stripped.hrrSamples = strapMeasured(metadata.hrrSamples)
        if metadata.distanceSource == .appleHealth { stripped.distanceMeters = nil }
        stripped.healthKitHROffsets = healthOffsets.isEmpty ? nil : healthOffsets.sorted()
        stripped.samples = metadata.samples.map { withoutHR(on: healthOffsets, in: $0) }
        stripped.analysisSnapshot = metadata.analysisSnapshot.map {
            let snapshot = withoutAppleHealthFigures(withoutHealthCrossingHR($0, healthOffsets: healthOffsets), of: metadata)
            return healthOffsets.isEmpty ? snapshot : snapshot.withHeartRateZones(.withheld)
        }
        stripped.laps = metadata.laps?.map { lap in
            watchHR || lap.spans(healthOffsets) ? lap.withHeartRate(average: nil, max: nil) : lap
        }
        guard watchHR else { return stripped }
        stripped.splits = stripped.splits?.map { $0.withAverageHR(nil) }
        return stripped
    }

    /// The analysis snapshot without what it measured from a distance or
    /// along a route Apple Health supplied (`WorkoutMetadata.distanceSource`,
    /// `routeFromAppleHealth`, `elevationFromAppleHealth`).
    private static func withoutAppleHealthFigures(
        _ snapshot: WorkoutAnalysisSnapshot, of metadata: WorkoutMetadata
    ) -> WorkoutAnalysisSnapshot {
        let (route, elevation) = (metadata.routeMayBeFromAppleHealth, metadata.elevationMayBeFromAppleHealth)
        if route || elevation { return snapshot.withoutAppleHealthRoute(elevation: elevation) }
        return metadata.distanceSource == .appleHealth ? snapshot.withoutDistancePace() : snapshot
    }

    /// The workout without a route read from an Apple Watch workout in Apple
    /// Health (`WorkoutMetadata.routeFromAppleHealth`): its polyline, fix
    /// times and segment starts, the splits measured along it, and the
    /// elevation measured along it when no barometer did
    /// (`elevationFromAppleHealth`). The marks themselves travel: they are
    /// Emuqu's own record of where the data came from.
    private static func withoutAppleHealthRoute(_ metadata: WorkoutMetadata) -> WorkoutMetadata {
        var stripped = metadata
        if metadata.routeMayBeFromAppleHealth {
            stripped.gpsPolyline = nil
            stripped.gpsFixTimes = nil
            stripped.gpsSegmentStarts = nil
            stripped.splits = nil
        }
        if metadata.elevationMayBeFromAppleHealth {
            stripped.elevationGainMeters = nil
            stripped.elevationLossMeters = nil
        }
        return stripped
    }

    /// The workout without the names of the saved routes it followed or was
    /// estimated along when the route may be Apple Health's
    /// (`recognizedRouteNameMayBeFromAppleHealth`,
    /// `extrapolationNameMayBeFromAppleHealth`). The marks travel.
    private static func withoutAppleHealthRouteNames(_ metadata: WorkoutMetadata) -> WorkoutMetadata {
        var stripped = metadata
        if metadata.recognizedRouteNameMayBeFromAppleHealth { stripped.recognizedRouteName = nil }
        if metadata.extrapolationNameMayBeFromAppleHealth { stripped.extrapolationRouteName = nil }
        return stripped
    }

    /// Only the samples computed from the strap's own RR stream; nil when none.
    private static func strapMeasured(_ samples: [HRRSample]?) -> [HRRSample]? {
        let strap = (samples ?? []).filter { $0.provenance == .strap }
        return strap.isEmpty ? nil : strap
    }

    /// The per-second samples with the heart rate cleared on each row at
    /// `offsets`: Apple Watch wrist HR read from Apple Health.
    private static func withoutHR(on offsets: Set<Int>, in samples: [WorkoutSample]) -> [WorkoutSample] {
        guard !offsets.isEmpty else { return samples }
        return samples.map { offsets.contains($0.offsetSec) ? $0.withHeartRate(nil) : $0 }
    }

    /// The analysis snapshot without the α1 crossing's heart rate when it was
    /// read off a row at `healthOffsets`, and without the hero narrative that
    /// quotes it. The narratives are marked for a rebuild
    /// (`WorkoutAnalysisSnapshot.needsRebuild`), so each device writes them
    /// again from the heart rate it holds.
    private static func withoutHealthCrossingHR(
        _ snapshot: WorkoutAnalysisSnapshot, healthOffsets: Set<Int>
    ) -> WorkoutAnalysisSnapshot {
        guard let offset = snapshot.firstAT1CrossingOffsetSec, healthOffsets.contains(offset),
              snapshot.firstAT1CrossingHR != nil
        else { return snapshot }
        var stripped = snapshot
        stripped.firstAT1CrossingHR = nil
        stripped.heroNarrative = nil
        stripped.narrativeLanguage = nil
        return stripped
    }

    /// The factor with its line and the numbers the line quotes replaced.
    private static func withDetail(
        _ detail: String, facts: ScoreFactorFacts?, on factor: RecoveryScoreCalculator.ScoreFactor
    ) -> RecoveryScoreCalculator.ScoreFactor {
        RecoveryScoreCalculator.ScoreFactor(
            label: factor.label, detail: detail, score: factor.score, weight: factor.weight, impact: factor.impact,
            facts: facts
        )
    }

    // MARK: Restoring

    /// The local VO2max and recent-workout list on the iCloud copy's load
    /// figures. The snapshot is frozen at waking, so a missing iCloud copy
    /// keeps the local one.
    private static func restoring(_ remote: TrainingContext?, from local: TrainingContext?) -> TrainingContext? {
        guard let remote else { return local }
        guard let local, remote.vo2Max == nil, remote.recentWorkouts == nil else { return remote }
        return remote.withHealthReadings(vo2Max: local.vo2Max, recentWorkouts: local.recentWorkouts)
    }

    /// The local training context, and, when both copies are the same
    /// analysis, the local daytime resting heart rate with the dip computed
    /// from it, and the sleep-segment label.
    private static func restoring(_ remote: HRVAnalysisResult, from local: HRVAnalysisResult?) -> HRVAnalysisResult {
        guard let local else { return remote }
        var merged = remote
        merged.trainingContext = restoring(remote.trainingContext, from: local.trainingContext)
        guard remote.analysisDate == local.analysisDate, remote.windowStart == local.windowStart else { return merged }
        merged.analysisSegmentLabel = remote.analysisSegmentLabel ?? local.analysisSegmentLabel
        if let metrics = remote.ansMetrics, metrics.daytimeRestingHR == nil,
           let held = local.ansMetrics?.daytimeRestingHR {
            merged = merged.withANSMetrics(metrics.withDaytimeRestingHR(
                held, nocturnalHRDip: metrics.nocturnalHRDip ?? local.ansMetrics?.nocturnalHRDip
            ))
        }
        return merged
    }

    /// The local text of each row the upload emptied, with the numbers it
    /// quotes, when the row's sub-score is the one that text explains, and the
    /// local SpO₂ penalty line and flag when the composite is the one they
    /// explain, and the local night settings the score was computed with
    /// when the composite is the same score.
    private static func restoring(
        _ remote: RecoveryScoreCalculator.ScoreBreakdown?, from local: RecoveryScoreCalculator.ScoreBreakdown?
    ) -> RecoveryScoreCalculator.ScoreBreakdown? {
        guard let remote, let local else { return remote }
        let factors = remote.factors.map { factor in
            guard factor.detail.isEmpty,
                  let held = local.factors.first(where: { $0.label == factor.label && $0.score == factor.score })
            else { return factor }
            return withDetail(held.detail, facts: held.facts, on: factor)
        }
        let heldSpO2 = local.spo2PenaltyApplied && !remote.spo2PenaltyApplied && local.compositeScore == remote.compositeScore
        return RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: remote.compositeScore, tier: remote.tier, factors: factors,
            penalties: heldSpO2 ? local.penalties : remote.penalties,
            spo2PenaltyApplied: heldSpO2 || remote.spo2PenaltyApplied,
            scoringVersion: remote.scoringVersion,
            scoredWith: local.compositeScore == remote.compositeScore ? local.scoredWith : remote.scoredWith
        )
    }

    /// Keys of the AI snapshot the upload can leave out: the heart rate
    /// Apple Health supplied, the motion readings with the distance and
    /// paces the pedometer may have measured, the max heart rate set from
    /// an age Apple Health filled, and the trends worked out from rows that
    /// may carry either (`HealthDataShaping.trendContextKeys`).
    static let locallyKeptContextKeys: Set<String> = heartRateContextKeys
        .union(HealthDataShaping.motionContextKeys)
        .union(HealthDataShaping.distanceAndPaceContextKeys)
        .union([HealthDataShaping.maxHeartRateContextKey])
        .union(HealthDataShaping.trendContextKeys)

    /// The local entries of the AI snapshot the iCloud copy lacks, of the
    /// keys the upload can leave out. The snapshot is the one taken at Stop,
    /// which a trim does not change.
    private static func restoringLocalContext(_ remote: [String: String]?, from local: [String: String]?) -> [String: String]? {
        guard var remote, let local else { return remote }
        for key in locallyKeptContextKeys where remote[key] == nil {
            remote[key] = local[key]
        }
        return remote
    }

    /// `sameSpan` when both copies start and end at the same time: only then
    /// does this device's distance, route, motion readings and figures
    /// measured over the workout describe the iCloud copy's workout. A trim
    /// made on another device moves the start or end, and the copy it
    /// uploaded carries none of them, so the untrimmed ones here are not put
    /// back on it and those fields stay empty.
    private static func restoring(_ remote: WorkoutMetadata, from local: WorkoutMetadata?, sameSpan: Bool) -> WorkoutMetadata {
        var metadata = remote
        metadata.hrrSamples = restoring(remote.hrrSamples, from: local?.hrrSamples)
        metadata.distanceMeters = remote.distanceMeters ?? (sameSpan ? local?.distanceMeters : nil)
        metadata.distanceSource = restoringDistanceSource(remote, from: local, sameSpan: sameSpan)
        restoreRowMarks(into: &metadata, from: local)
        restoreAppleHealthRouteNames(into: &metadata, from: local)
        metadata.samples = restoringHealthKitHR(metadata, from: local)
        metadata.splits = restoringHR(remote.splits, from: local?.splits)
        metadata.laps = restoringHR(remote.laps, from: local?.laps)
        if sameSpan {
            restoreAppleHealthRoute(into: &metadata, from: local)
            restoreMotionReadings(into: &metadata, from: local)
            restoreFiguresOfTheRows(into: &metadata, from: local)
        }
        metadata.analysisSnapshot = remote.analysisSnapshot.map { restoring($0, from: local, sameSpan: sameSpan) }
        metadata.sensorTrace = restoringSensorTrace(remote.sensorTrace, from: local?.sensorTrace, sameSpan: sameSpan)
        // Uploaded, but a build that does not know them drops them when it
        // saves the session again: this device's copies stay.
        metadata.effortTags = remote.effortTags ?? local?.effortTags
        return metadata
    }

    /// The iCloud copy's analysis snapshot with this device's α1 crossing
    /// heart rate, its figures measured from a distance or route the upload
    /// left out, and, when both copies span the same time, its zone times
    /// and calories (`WorkoutAnalysisSnapshot.restoringProfileFigures`).
    private static func restoring(
        _ remote: WorkoutAnalysisSnapshot, from local: WorkoutMetadata?, sameSpan: Bool
    ) -> WorkoutAnalysisSnapshot {
        let snapshot = restoringAppleHealthFigures(restoringCrossingHR(remote, from: local?.analysisSnapshot), from: local)
        guard sameSpan, let held = local?.analysisSnapshot else { return snapshot }
        return snapshot.restoringProfileFigures(from: held)
    }

    /// This device's active energy and METs load where the iCloud copy has
    /// none: the upload leaves the energy out when it rests on Apple Health
    /// or a pedometer row's METs, and a build that does not know the stored
    /// load drops it. Run only when both copies span the same time.
    private static func restoreFiguresOfTheRows(into metadata: inout WorkoutMetadata, from local: WorkoutMetadata?) {
        metadata.activeKilocalories = metadata.activeKilocalories ?? local?.activeKilocalories
        metadata.metLoad = metadata.metLoad ?? local?.metLoad
    }

    /// This device's cadence on every row, and its distance and pace on each
    /// row the pedometer may have measured (`pedometerRows`), where the
    /// iCloud copy's row has none: the upload left them out
    /// (`HealthDataShaping.withoutMotionReadings`). Run only when both copies
    /// span the same time, so a row's offset names the same second.
    private static func restoreMotionReadings(into metadata: inout WorkoutMetadata, from local: WorkoutMetadata?) {
        guard let samples = metadata.samples, let localSamples = local?.samples else { return }
        let held = Dictionary(localSamples.map { ($0.offsetSec, $0) }, uniquingKeysWith: { first, _ in first })
        let pedometerRows = metadata.pedometerRows
        metadata.samples = samples.map { row in
            guard let localRow = held[row.offsetSec] else { return row }
            return row.restoringMotionReadings(from: localRow, distanceAndPace: pedometerRows.contains(row.offsetSec))
        }
    }

    /// The iCloud copy's sensor trace with this device's barometer readings
    /// when the upload left them out and both copies span the same time; with
    /// no trace (the upload held only barometer readings, or a build that
    /// does not know traces saved it), this device's when both copies span
    /// the same time, else none.
    private static func restoringSensorTrace(
        _ remote: WorkoutSensorTrace?, from local: WorkoutSensorTrace?, sameSpan: Bool
    ) -> WorkoutSensorTrace? {
        guard sameSpan, let local else { return remote }
        guard var merged = remote else { return local }
        if merged.barometer.isEmpty { merged.barometer = local.barometer }
        return merged
    }

    /// This device's marks of the rows whose heart rate came from Apple
    /// Health, and of those the pedometer measured, where the iCloud copy
    /// has none: a copy written before the rows were marked, or by a build
    /// that does not keep them. This device's lists keep the next upload from
    /// sending that heart rate, and a provider that may train on its input
    /// from being given those rows.
    private static func restoreRowMarks(into metadata: inout WorkoutMetadata, from local: WorkoutMetadata?) {
        metadata.healthKitHROffsets = metadata.healthKitHROffsets ?? local?.healthKitHROffsets
        metadata.pedometerOffsets = metadata.pedometerOffsets ?? local?.pedometerOffsets
    }

    /// This device's names of the saved routes the workout followed or was
    /// estimated along, where the iCloud copy has none because the route may
    /// be Apple Health's (`withoutAppleHealthRouteNames`), each with its
    /// mark, so the next upload leaves it out again. The route a workout
    /// followed does not depend on its span, so a trimmed copy takes that
    /// name too; the estimate's name comes back only beside the same
    /// estimate.
    private static func restoreAppleHealthRouteNames(into metadata: inout WorkoutMetadata, from local: WorkoutMetadata?) {
        guard let local else { return }
        if metadata.recognizedRouteName == nil, local.recognizedRouteNameMayBeFromAppleHealth {
            metadata.recognizedRouteName = local.recognizedRouteName
            metadata.recognizedRouteFromAppleHealth = local.recognizedRouteFromAppleHealth
        }
        if metadata.extrapolationRouteName == nil, local.extrapolationNameMayBeFromAppleHealth,
           metadata.extrapolatedTRIMP == local.extrapolatedTRIMP {
            metadata.extrapolationRouteName = local.extrapolationRouteName
            metadata.extrapolationRouteFromAppleHealth = local.extrapolationRouteFromAppleHealth
        }
    }

    /// This device's route read from Apple Health, with the splits measured
    /// along it, and the elevation measured along it, each where the iCloud
    /// copy has none: the upload left them out (`withoutAppleHealthRoute`).
    /// Each comes back with its mark, so the next upload leaves it out again.
    /// Run only when both copies span the same time: a copy trimmed on
    /// another device keeps the mark and no route here, and "Recover route
    /// from Watch" reads the trimmed span's route from Apple Health again.
    private static func restoreAppleHealthRoute(into metadata: inout WorkoutMetadata, from local: WorkoutMetadata?) {
        guard let local else { return }
        if local.routeMayBeFromAppleHealth, metadata.gpsPolyline == nil {
            metadata.gpsPolyline = local.gpsPolyline
            metadata.gpsFixTimes = local.gpsFixTimes
            metadata.gpsSegmentStarts = local.gpsSegmentStarts
            metadata.splits = metadata.splits ?? local.splits
            metadata.routeFromAppleHealth = true
        }
        if local.elevationMayBeFromAppleHealth, metadata.elevationGainMeters == nil {
            metadata.elevationGainMeters = local.elevationGainMeters
            metadata.elevationLossMeters = local.elevationLossMeters
            metadata.elevationFromAppleHealth = true
        }
    }

    /// The iCloud copy's analysis snapshot with this device's figures measured
    /// from a distance Apple Health supplied or the pedometer may have
    /// measured, or along a route Apple Health supplied, which the upload left
    /// out (`withoutAppleHealthFigures`, `HealthDataShaping.withoutMotionReadings`).
    private static func restoringAppleHealthFigures(
        _ remote: WorkoutAnalysisSnapshot, from local: WorkoutMetadata?
    ) -> WorkoutAnalysisSnapshot {
        guard let local, let held = local.analysisSnapshot,
              local.routeMayBeFromAppleHealth || local.elevationMayBeFromAppleHealth || local.distanceSource == .appleHealth
                  || local.distanceMayBeFromPedometer
        else { return remote }
        return remote.restoringAppleHealthFigures(from: held)
    }

    /// The iCloud copy's distance source; with none (a copy saved by a build
    /// that does not know it), this device's, provided the merged copy keeps
    /// the distance that source measured: the copy carries the same
    /// distance, or carries none and both copies span the same time, so this
    /// device's distance is put back (`restoring(_:from:sameSpan:)`).
    private static func restoringDistanceSource(
        _ remote: WorkoutMetadata, from local: WorkoutMetadata?, sameSpan: Bool
    ) -> WorkoutDistanceSource? {
        guard remote.distanceSource == nil, let local else { return remote.distanceSource }
        let keepsLocalDistance = remote.distanceMeters == nil ? sameSpan : remote.distanceMeters == local.distanceMeters
        return keepsLocalDistance ? local.distanceSource : nil
    }

    /// The iCloud copy's analysis snapshot with this device's α1 crossing
    /// heart rate and the narrative quoting it, when the upload left them out
    /// of the same crossing.
    private static func restoringCrossingHR(
        _ remote: WorkoutAnalysisSnapshot, from local: WorkoutAnalysisSnapshot?
    ) -> WorkoutAnalysisSnapshot {
        guard let local, remote.firstAT1CrossingHR == nil, let held = local.firstAT1CrossingHR,
              remote.firstAT1CrossingOffsetSec == local.firstAT1CrossingOffsetSec
        else { return remote }
        var merged = remote
        merged.firstAT1CrossingHR = held
        merged.heroNarrative = local.heroNarrative
        merged.narrativeLanguage = local.narrativeLanguage
        return merged
    }

    /// The iCloud copy's per-second samples with this device's heart rate put
    /// back on each row the upload cleared (listed in `healthKitHROffsets`).
    /// A row the iCloud copy still carries a heart rate for keeps it.
    private static func restoringHealthKitHR(_ remote: WorkoutMetadata, from local: WorkoutMetadata?) -> [WorkoutSample]? {
        guard let samples = remote.samples else { return nil }
        let offsets = Set(remote.healthKitHROffsets ?? [])
        guard !offsets.isEmpty, let localSamples = local?.samples else { return samples }
        let localHR = Dictionary(localSamples.map { ($0.offsetSec, $0.heartRate) }, uniquingKeysWith: { first, _ in first })
        return samples.map { row in
            guard row.heartRate == nil, offsets.contains(row.offsetSec), let held = localHR[row.offsetSec] ?? nil
            else { return row }
            return row.withHeartRate(held)
        }
    }

    /// The iCloud copy's splits with this device's heart rate on each split
    /// the upload cleared.
    private static func restoringHR(_ remote: [Split]?, from local: [Split]?) -> [Split]? {
        guard let remote, let local else { return remote }
        return remote.map { split in
            guard split.averageHR == nil,
                  let held = local.first(where: { $0.index == split.index && $0.durationSeconds == split.durationSeconds })
            else { return split }
            return split.withAverageHR(held.averageHR)
        }
    }

    /// The iCloud copy's laps with this device's heart rate on each lap the
    /// upload cleared.
    private static func restoringHR(_ remote: [Lap]?, from local: [Lap]?) -> [Lap]? {
        guard let remote, let local else { return remote }
        return remote.map { lap in
            guard lap.averageHR == nil, lap.maxHR == nil,
                  let held = local.first(where: { $0.index == lap.index && $0.startOffsetSec == lap.startOffsetSec })
            else { return lap }
            return lap.withHeartRate(average: held.averageHR, max: held.maxHR)
        }
    }

    /// The iCloud copy's strap samples plus the local Watch and HealthKit
    /// ones, unless the iCloud copy already carries those.
    private static func restoring(_ remote: [HRRSample]?, from local: [HRRSample]?) -> [HRRSample]? {
        let remoteSamples = remote ?? []
        guard remoteSamples.allSatisfy({ $0.provenance == .strap }) else { return remote }
        let combined = remoteSamples + (local ?? []).filter { $0.provenance != .strap }
        return combined.isEmpty ? nil : combined
    }
}

// MARK: - Copies with one reading replaced

extension HRVSession {
    /// Whether `other` starts and ends where this session does, to the
    /// second, so figures measured over one span still describe the other. A
    /// trim moves the start or end.
    func spansSameTime(as other: HRVSession) -> Bool {
        guard abs(startDate.timeIntervalSince(other.startDate)) < 1 else { return false }
        guard let end = endDate, let otherEnd = other.endDate else { return endDate == other.endDate }
        return abs(end.timeIntervalSince(otherEnd)) < 1
    }
}

extension HRVAnalysisResult {
    /// This result with `ansMetrics` replaced and every other field kept.
    func withANSMetrics(_ metrics: ANSMetrics?) -> HRVAnalysisResult {
        HRVAnalysisResult(
            windowStart: windowStart, windowEnd: windowEnd, timeDomain: timeDomain,
            frequencyDomain: frequencyDomain, nonlinear: nonlinear, ansMetrics: metrics,
            artifactPercentage: artifactPercentage, cleanBeatCount: cleanBeatCount, analysisDate: analysisDate,
            windowStartMs: windowStartMs, windowEndMs: windowEndMs, windowMeanHR: windowMeanHR,
            windowHRStability: windowHRStability, windowSelectionReason: windowSelectionReason, windowSelection: windowSelection,
            windowRelativePosition: windowRelativePosition, isConsolidated: isConsolidated,
            isOrganizedRecovery: isOrganizedRecovery, windowClassification: windowClassification,
            organizedRecoveryZones: organizedRecoveryZones, peakCapacity: peakCapacity,
            trainingContext: trainingContext, analysisSegmentLabel: analysisSegmentLabel, isReanalysis: isReanalysis,
            overnightNadirHR: overnightNadirHR, overnightNadirTimeMs: overnightNadirTimeMs,
            overnightMinHR: overnightMinHR, overnightMaxHR: overnightMaxHR, overnightMeanHR: overnightMeanHR,
            estimatedMetrics: estimatedMetrics
        )
    }
}

extension ANSMetrics {
    /// These metrics with the daytime resting heart rate and the nocturnal
    /// dip computed from it replaced together. The dip and the nocturnal
    /// median, which stays, give the heart rate back
    /// (`HRVAnalysisPipeline.nocturnalHRDip`), so neither travels without
    /// the other.
    func withDaytimeRestingHR(_ heartRate: Double?, nocturnalHRDip dip: Double?) -> ANSMetrics {
        ANSMetrics(
            stressIndex: stressIndex, pnsIndex: pnsIndex, snsIndex: snsIndex, readinessScore: readinessScore,
            respirationRate: respirationRate, nocturnalHRDip: dip,
            daytimeRestingHR: heartRate, nocturnalMedianHR: nocturnalMedianHR
        )
    }
}

extension Split {
    func withAverageHR(_ heartRate: Double?) -> Split {
        Split(
            index: index, distanceMeters: distanceMeters, durationSeconds: durationSeconds, averageHR: heartRate,
            averagePaceSecPerKm: averagePaceSecPerKm, elevationGainMeters: elevationGainMeters, averageAlpha1: averageAlpha1
        )
    }
}

extension WorkoutSample {
    /// This row with `local`'s cadence where it has none, and, when
    /// `distanceAndPace`, `local`'s distance, pace and METs where it has
    /// neither distance nor pace; every other field kept.
    func restoringMotionReadings(from local: WorkoutSample, distanceAndPace: Bool) -> WorkoutSample {
        let restoresDistance = distanceAndPace && distanceMeters == nil && paceSecPerKm == nil
        return WorkoutSample(
            offsetSec: offsetSec, heartRate: heartRate,
            distanceMeters: restoresDistance ? local.distanceMeters : distanceMeters,
            paceSecPerKm: restoresDistance ? local.paceSecPerKm : paceSecPerKm,
            cadenceStepsPerMin: cadenceStepsPerMin ?? local.cadenceStepsPerMin, altitudeMeters: altitudeMeters,
            alpha1: alpha1, mets: restoresDistance ? local.mets : mets, powerWatts: powerWatts
        )
    }
}

extension Lap {
    /// Whether the lap's span holds one of the per-second rows at `offsets`.
    func spans(_ offsets: Set<Int>) -> Bool {
        offsets.contains { Double($0) >= startOffsetSec && Double($0) <= endOffsetSec }
    }

    func withHeartRate(average: Double?, max: Double?) -> Lap {
        Lap(
            index: index, startOffsetSec: startOffsetSec, endOffsetSec: endOffsetSec, distanceMeters: distanceMeters,
            averageHR: average, maxHR: max, averagePaceSecPerKm: averagePaceSecPerKm
        )
    }
}
