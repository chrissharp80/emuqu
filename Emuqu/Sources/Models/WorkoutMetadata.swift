import Foundation

/// All workout-specific data attached to an HRVSession whose sessionType is
/// `.workout`. Non-workout sessions leave this nil.
///
/// Design note: workouts reuse the HRVSession container (RRSeries, archive,
/// CloudKit sync, baseline tracking). This struct holds only the
/// workout-flavoured extras — motion, geography, splits, HRR, and the few
/// workout-specific computed metrics that aren't already part of
/// HRVAnalysisResult.
struct WorkoutMetadata: Codable, Equatable {
    static let currentSchemaVersion = 1

    let sport: Sport
    /// The stored sport string when this build does not know it (a sport
    /// added by a newer build, synced from another device). `sport` then
    /// reads `.run`; encoding writes this string back so a re-save here does
    /// not overwrite the other device's sport. Nil for every known sport.
    private(set) var unrecognizedSportRawValue: String?

    // MARK: Motion / geography
    /// zlib-compressed encoded polyline of the GPS track (nil for indoor sessions
    /// or sessions where the user denied location permission).
    var gpsPolyline: Data?
    /// When each fix of `gpsPolyline` was taken
    /// (`WorkoutAnalyzer.encodeFixTimes`, read by
    /// `GPXExporter.recordedFixTimes`). Nil for workouts recorded before it
    /// was stored, or re-saved by a build that drops it; their exports
    /// spread the fix times evenly.
    var gpsFixTimes: Data?
    /// The fixes of `gpsPolyline` that begin a new recorded segment: a GPX
    /// `<trkseg>` or `<trk>`, a separate Apple Health route, or a pause the
    /// source stopped recording through. No distance, time or line is taken
    /// from the fix before one to it (`TrackSegments`). Nil for one segment.
    var gpsSegmentStarts: [Int]?
    /// Total distance covered in meters (GPS-derived, treadmill pedometer, or
    /// indoor-bike trainer).
    var distanceMeters: Double?
    /// The sensor `distanceMeters` came from. Nil for a workout saved before
    /// it was kept, one rebuilt from per-second rows that do not say which
    /// sensor led, and one with no distance (`distanceMayBeFromPedometer`).
    var distanceSource: WorkoutDistanceSource?
    /// True when the route (`gpsPolyline`, `gpsFixTimes`, `gpsSegmentStarts`)
    /// and the splits measured along it were read from an Apple Watch
    /// workout in Apple Health (`SessionRecoveryCoordinator.recoverRouteFromAppleWatch`):
    /// they stay out of iCloud and away from a provider that may train on its
    /// input (`CloudSessionPayload.withoutAppleHealthReadings`). False for the
    /// phone's own route in a rebuild; nil when nothing recorded it
    /// (`routeMayBeFromAppleHealth`).
    var routeFromAppleHealth: Bool?
    /// True when the elevation gain and loss were measured along that route
    /// (no barometer reading was kept); false when a rebuild measured it
    /// otherwise; nil when nothing recorded it.
    var elevationFromAppleHealth: Bool?

    /// Whether the route may be Apple Health's: marked so, or the route of a
    /// rebuilt workout (`recoveredAt`) saved before rebuilds recorded where
    /// their route came from, which may have been read from an Apple Watch
    /// workout. Every reader that keeps a route from iCloud or from a
    /// provider that may train on its input asks this, never the mark alone.
    var routeMayBeFromAppleHealth: Bool {
        routeFromAppleHealth ?? (recoveredAt != nil)
    }

    /// The same for the elevation measured along that route.
    var elevationMayBeFromAppleHealth: Bool {
        elevationFromAppleHealth ?? (recoveredAt != nil)
    }
    /// Total elevation gain in meters.
    var elevationGainMeters: Double?
    var elevationLossMeters: Double?

    // MARK: Segmented timeline
    var splits: [Split]?
    var laps: [Lap]?
    var liveMarkers: [LiveMarker]?
    /// Each pause of the recording: the active second it began at and how
    /// long it lasted. Maps a wall-clock moment to the pause-excluded
    /// `offsetSec` of the per-second samples (`activeOffset(forWallClockSeconds:)`).
    /// Nil for a workout without pauses or recorded before this existed.
    var pauseSpans: [WorkoutPauseSpan]?
    /// The workout's active time when it was saved: the wall clock from
    /// start to end less every pause. The per-second samples can hold far
    /// less (a workout with no sensor records none while the phone is
    /// locked), so where this is stored it is the duration shown
    /// (`WorkoutActiveTime`). Nil for a workout saved without it, which
    /// reads its duration from the samples.
    var activeSeconds: Double?

    // MARK: Per-tick time series
    /// Per-second samples of HR, pace, cadence, altitude, α1, METs. Drives
    /// the post-workout charts and the per-row CSV/TCX export columns.
    /// Optional: older sessions (before this field existed) simply don't have
    /// a time series and charts degrade to showing only aggregates.
    var samples: [WorkoutSample]?
    /// `offsetSec` of each sample whose heart rate came from Apple Health
    /// (Apple Watch wrist HR) rather than the strap. The iCloud upload drops
    /// those rows' heart rate; this device keeps it. Nil when no row did.
    var healthKitHROffsets: [Int]?
    /// `offsetSec` of each sample whose distance or pace the iPhone
    /// pedometer measured (`WorkoutCapture.pedometerOffsets`), a Core Motion
    /// reading a provider that may train on its input is not given
    /// (`HealthDataShaping`, `pedometerRows`). Empty when no row was. Nil for
    /// a workout saved before the rows were marked.
    var pedometerOffsets: [Int]?
    /// Every GPS fix with its chip speed, and every barometer reading, as
    /// recorded: what the VO2max estimate reads grade and speed from. App-
    /// recorded like `gpsPolyline`, so it travels to iCloud as the route does.
    /// Nil for indoor sports and for workouts saved before it was kept.
    var sensorTrace: WorkoutSensorTrace?
    /// The surface, pack and poles the user gave for a walk, hike or run, at
    /// the start or later. Nil when never answered.
    var effortTags: WorkoutEffortTags?

    // MARK: Post-session physiology
    /// Heart-rate recovery samples captured opportunistically in the post-stop
    /// window. Tier fallback: strap > Watch > HealthKit-computed. Absence is OK.
    var hrrSamples: [HRRSample]?

    /// Aerobic decoupling (Pa:Hr) as a percentage. Difference between
    /// first-half and second-half efficiency (pace / HR). Values above ~5%
    /// suggest cardiac drift or efficiency loss mid-session.
    var decouplingPercent: Double?

    /// Efficiency Factor (normalized pace ÷ average HR) for this session.
    var efficiencyFactor: Double?

    /// Lucia TRIMP keyed to the user's HRVT-derived thresholds when available,
    /// otherwise falls back to %HRmax zones.
    var luciaTRIMP: Double?

    /// Heart-rate Training Stress Score (TrainingPeaks convention).
    var hrTSS: Double?

    /// Whether `decouplingPercent` reads cardiac drift: the pace was held
    /// between the halves (`WorkoutAnalyzer.decouplingMeasuresDrift`).
    var decouplingMeasuresDrift: Bool {
        WorkoutAnalyzer.decouplingMeasuresDrift(samples ?? [])
    }

    /// `decouplingPercent` when it reads drift; nil when the pace changed
    /// between the halves.
    var driftDecouplingPercent: Double? {
        decouplingMeasuresDrift ? decouplingPercent : nil
    }

    /// The METs load (`computedMETLoad`) worked out from the rows when they
    /// were saved, kept so the load reads the same where a row's METs are
    /// left out (`HealthDataShaping.withoutMotionReadings`): on another
    /// device that pulled the workout, and for a provider that may train on
    /// its input. Nil for a workout saved before it was kept, until
    /// `WorkoutMETLoadBackfill` fills it on the device that holds the rows.
    var metLoad: Double?

    /// Active energy, kcal, written just after the workout was saved
    /// (`WorkoutEnergyWriteBack`): the per-tick METs plus the climb, at the
    /// body weight in effect on the workout's date
    /// (`WorkoutEnergy.savedKilocalories`). Every calorie
    /// figure for the workout reads it (`WorkoutEnergy.activeKilocalories(of:)`).
    /// Nil for a workout saved without it, whose calories come from its
    /// samples at the Settings weight.
    var activeKilocalories: Double?

    /// True when the AI snapshot's max heart rate and the analysis
    /// snapshot's zone times were worked out at a max heart rate set by
    /// formula from a birthday Apple Health filled in; false when not; nil on
    /// a workout saved before it was recorded. Recorded as they are worked
    /// out (`WorkoutMetadata+AppleHealthMarks.swift`).
    var maxHeartRateFromAppleHealth: Bool?
    /// The same for the active energy and the snapshot's calories and a body
    /// weight Apple Health filled in or supplied (`WorkoutEnergyWriteBack`).
    var bodyWeightFromAppleHealth: Bool?

    // MARK: Pre-computed analysis snapshot
    //
    // Persistable, once-computed derivations of the session's raw
    // sample stream. Stored here so every summary render reads cached
    // fields instead of re-iterating thousands of samples per SwiftUI
    // body pass. Populated at `WorkoutRecorder.finalizeSession()`; for
    // pre-fix sessions it computes on first summary open and writes
    // back. `nil` means "not yet computed."
    var analysisSnapshot: WorkoutAnalysisSnapshot?

    // MARK: Partial / recovered session

    /// Why the session ended without a clean Stop tap. Set only when
    /// the workout was reconstructed by the launch-time recovery path
    /// from on-disk backups. `nil` for normal, completed workouts.
    /// The summary UI renders an "Estimated — partial data" badge
    /// when this is non-nil, and the dashboard distinguishes recovered
    /// sessions from clean ones in totals.
    var partialDataReason: PartialDataReason?

    /// When the recovery ran. Surfaces in the summary as
    /// "Restored from backup at …" so the user can correlate with
    /// what they remember from the interrupted workout.
    var recoveredAt: Date?

    /// TRIMP extrapolated from prior sessions on the same saved route
    /// when the recorded HR doesn't cover the full distance. Always
    /// rendered alongside `luciaTRIMP` so the user sees the recorded value
    /// AND the route-extrapolated estimate. It becomes the workout's load
    /// only when `routeEstimateReplacesHRLoad` says the recorded HR load is
    /// a strap dropout (see `preferredTrainingLoad`).
    var extrapolatedTRIMP: Double?

    /// Confidence in the route-based extrapolation, 0..1. Function of
    /// (a) how many prior sessions matched the route and (b) how
    /// consistent their TRIMP/distance ratio was. Surfaced in the UI
    /// as a quality hint ("based on 3 prior runs of this route") so
    /// the user can judge whether to trust the estimate.
    var extrapolationConfidence: Double?

    /// Display name of the saved route used for extrapolation, copied
    /// here so the summary doesn't need to re-resolve the route ID
    /// against `SavedRouteStore` on every render.
    var extrapolationRouteName: String?
    /// True when that route may be one read from an Apple Watch workout in
    /// Apple Health (`SavedRoute.mayBeFromAppleHealth`); false when not; nil
    /// on a workout saved before it was recorded
    /// (`extrapolationNameMayBeFromAppleHealth`).
    var extrapolationRouteFromAppleHealth: Bool?

    /// Name of the saved-library route this workout was
    /// bound to at start (auto-recognized OR user-loaded). Distinct
    /// from `extrapolationRouteName` (which is set only when TRIMP is
    /// extrapolated from prior data); this is set on EVERY clean
    /// workout that ran on a recognized route, so per-route history
    /// queries can reliably filter past sessions for "the same loop."
    /// Nil for unbound / one-off GPX runs.
    var recognizedRouteName: String?
    /// The same mark for the route `recognizedRouteName` names
    /// (`recognizedRouteNameMayBeFromAppleHealth`).
    var recognizedRouteFromAppleHealth: Bool?

    // MARK: Environment (heat acclimatization)

    /// Weather at the session, captured at finalize from the live
    /// `WeatherService` snapshot. Persisted so the heat-acclimatization model
    /// can replay each workout's heat exposure over time; a workout with no
    /// snapshot is left out of heat load. Nil for indoor sessions, older
    /// sessions, or when no weather fix was available.
    var weatherSnapshot: WorkoutWeatherSnapshot?

    // MARK: Subjective — "how did that feel?"

    /// 1-5 subjective workout-feeling rating the user submitted from the
    /// post-workout summary. Parallel to `HRVSession.morningFeeling` —
    /// captured separately so the subjective signal never contaminates
    /// the objective metrics (TRIMP, HRR, α1, etc.). Empty until the
    /// user picks one; `nil` means "not asked yet". Editable.
    ///
    /// Scale:
    ///   1 = Terrible (couldn't finish / injury flare / felt awful)
    ///   2 = Hard (struggled more than effort warranted)
    ///   3 = OK (expected level of effort, no red flags)
    ///   4 = Good (felt strong, executed well)
    ///   5 = Great (PR-worthy / best-in-recent-memory feel)
    var workoutFeeling: Int?

    /// Optional free-text note the user can attach ("heavy legs from
    /// yesterday," "fuelled well," etc.). Separate from the 1-5 to
    /// keep the rating clean for trend aggregation.
    var workoutFeelingNote: String?

    // MARK: Running power (from foot pod / Stryd)

    /// Average power in watts across the session when a power-capable foot pod
    /// was connected. Nil if no power data was captured.
    var averagePowerWatts: Double?
    /// Normalized power — 4th-root-mean-4th-power smoothing over 30 s windows.
    /// Standard TrainingPeaks convention; better reflects physiological stress
    /// than simple average when power varies (intervals, hills).
    var normalizedPowerWatts: Double?
    /// Maximum instantaneous power observed during the session.
    var peakPowerWatts: Int?

    /// Power-based Training Stress Score, computed only when an FTP anchor
    /// exists for this sport (running FTP for run/walk/hike, cycling FTP for
    /// bike sports). Formula: TSS = (NP/FTP)² × duration_hours × 100.
    /// Reference: Coggan, TrainingPeaks "Performance Manager" model.
    var powerTSS: Double?

    /// Intensity Factor — NP / FTP. 1.00 = right at threshold for the
    /// session's duration; > 1.05 sustained is unsustainable; < 0.75 is
    /// recovery / endurance.
    var intensityFactor: Double?

    /// Variability Index — NP / Avg Power. 1.00 = perfectly steady (TT,
    /// flat course); > 1.10 means the effort had real surges (intervals,
    /// rolling terrain). Together with NP this distinguishes "I held 240 W
    /// flat" from "I averaged 240 W with peaks at 600 W".
    var variabilityIndex: Double?

    /// FTP value in watts that was used to compute powerTSS / IF. Persisted
    /// alongside the metric so future analysis is auditable — if the user
    /// later updates their FTP, historical sessions still show the IF that
    /// reflected their fitness AT that time.
    var ftpAtTimeOfSession: Int?

    /// The mean heart rate of the per-second samples, the readings each
    /// split's heart rate is the mean of. Nil when no sample carries one.
    var meanSampleHeartRate: Double? {
        let readings = (samples ?? []).compactMap(\.heartRate)
        guard !readings.isEmpty else { return nil }
        return Double(readings.reduce(0, +)) / Double(readings.count)
    }

    // MARK: Rowing-specific (from Concept2 PM5)
    //
    // The PM5 reports several signals no other sport captures: stroke count,
    // average split pace (sec / 500 m), and drag factor (a calibration of
    // how much resistance the fan damper provides). Without persisting
    // these, post-summary for a rowing session would lose the row-specific
    // story — split pace is to a rower what min/mile is to a runner.
    /// Total stroke count for the session. PM5 odometer.
    var strokeCount: Int?
    /// Average split pace across the session, in seconds per 500 m. The
    /// PM5's native pace unit; rowers think in "splits", not in m/s.
    var averageSplitSecPer500m: Double?
    /// Drag factor — proxy for fan damper resistance. Typical 100–135.
    /// Sticky across the session; we capture the value at finish.
    var dragFactor: Int?

    // MARK: Lightweight init
    init(
        sport: Sport,
        gpsPolyline: Data? = nil,
        distanceMeters: Double? = nil,
        elevationGainMeters: Double? = nil,
        elevationLossMeters: Double? = nil,
        splits: [Split]? = nil,
        laps: [Lap]? = nil,
        liveMarkers: [LiveMarker]? = nil,
        samples: [WorkoutSample]? = nil,
        hrrSamples: [HRRSample]? = nil,
        decouplingPercent: Double? = nil,
        efficiencyFactor: Double? = nil,
        luciaTRIMP: Double? = nil,
        hrTSS: Double? = nil
    ) {
        self.sport = sport
        self.gpsPolyline = gpsPolyline
        self.distanceMeters = distanceMeters
        self.elevationGainMeters = elevationGainMeters
        self.elevationLossMeters = elevationLossMeters
        self.splits = splits
        self.laps = laps
        self.liveMarkers = liveMarkers
        self.samples = samples
        self.hrrSamples = hrrSamples
        self.decouplingPercent = decouplingPercent
        self.efficiencyFactor = efficiencyFactor
        self.luciaTRIMP = luciaTRIMP
        self.hrTSS = hrTSS
    }

    // MARK: Codable (explicit to allow additive schema evolution)

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sport
        case gpsPolyline, gpsFixTimes, gpsSegmentStarts, distanceMeters, distanceSource, elevationGainMeters, elevationLossMeters
        case routeFromAppleHealth, elevationFromAppleHealth
        case splits, laps, liveMarkers, pauseSpans, activeSeconds
        case samples, healthKitHROffsets, pedometerOffsets, sensorTrace, effortTags
        case hrrSamples, decouplingPercent, efficiencyFactor, luciaTRIMP, hrTSS, metLoad, activeKilocalories
        case maxHeartRateFromAppleHealth, bodyWeightFromAppleHealth
        case averagePowerWatts, normalizedPowerWatts, peakPowerWatts
        case powerTSS, intensityFactor, variabilityIndex, ftpAtTimeOfSession
        case strokeCount, averageSplitSecPer500m, dragFactor
        case workoutFeeling, workoutFeelingNote
        case analysisSnapshot
        case partialDataReason, recoveredAt
        case extrapolatedTRIMP, extrapolationConfidence, extrapolationRouteName, extrapolationRouteFromAppleHealth
        case recognizedRouteName, recognizedRouteFromAppleHealth
        case weatherSnapshot
    }

    // spec:long-function A Codable decoder cannot be decomposed in Swift:
    // every stored property must be initialized before any method on `self`
    // may be called, so a `private mutating func decodeX(...)` helper is
    // rejected outright, and `let` properties can only be assigned by `init`.
    // The alternatives are defaulting every property in its declaration (which
    // turns a missing assignment from a compile error into a silent nil) or
    // restructuring the on-disk JSON (a data migration, for a formatting rule).
    // Body is one assignment per field, in the same order as the encoder.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sport = try Self.decodedSport(from: c)
        unrecognizedSportRawValue = Self.unrecognizedSport(in: c)
        gpsPolyline = try c.decodeIfPresent(Data.self, forKey: .gpsPolyline)
        gpsFixTimes = try c.decodeIfPresent(Data.self, forKey: .gpsFixTimes)
        gpsSegmentStarts = c.optionalValue([Int].self, .gpsSegmentStarts)
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        distanceSource = c.optionalValue(WorkoutDistanceSource.self, .distanceSource)
        routeFromAppleHealth = c.optionalValue(Bool.self, .routeFromAppleHealth)
        elevationFromAppleHealth = c.optionalValue(Bool.self, .elevationFromAppleHealth)
        elevationGainMeters = try c.decodeIfPresent(Double.self, forKey: .elevationGainMeters)
        elevationLossMeters = try c.decodeIfPresent(Double.self, forKey: .elevationLossMeters)
        splits = try c.decodeIfPresent([Split].self, forKey: .splits)
        laps = try c.decodeIfPresent([Lap].self, forKey: .laps)
        liveMarkers = c.optionalValue([LiveMarker].self, .liveMarkers)
        pauseSpans = c.optionalValue([WorkoutPauseSpan].self, .pauseSpans)
        activeSeconds = try c.decodeIfPresent(Double.self, forKey: .activeSeconds)
        samples = try c.decodeIfPresent([WorkoutSample].self, forKey: .samples)
        healthKitHROffsets = try c.decodeIfPresent([Int].self, forKey: .healthKitHROffsets)
        pedometerOffsets = c.optionalValue([Int].self, .pedometerOffsets)
        sensorTrace = c.optionalValue(WorkoutSensorTrace.self, .sensorTrace)
        effortTags = c.optionalValue(WorkoutEffortTags.self, .effortTags)
        hrrSamples = c.optionalValue([HRRSample].self, .hrrSamples)
        decouplingPercent = try c.decodeIfPresent(Double.self, forKey: .decouplingPercent)
        efficiencyFactor = try c.decodeIfPresent(Double.self, forKey: .efficiencyFactor)
        luciaTRIMP = try c.decodeIfPresent(Double.self, forKey: .luciaTRIMP)
        hrTSS = try c.decodeIfPresent(Double.self, forKey: .hrTSS)
        metLoad = c.optionalValue(Double.self, .metLoad)
        activeKilocalories = try c.decodeIfPresent(Double.self, forKey: .activeKilocalories)
        maxHeartRateFromAppleHealth = c.optionalValue(Bool.self, .maxHeartRateFromAppleHealth)
        bodyWeightFromAppleHealth = c.optionalValue(Bool.self, .bodyWeightFromAppleHealth)
        averagePowerWatts = try c.decodeIfPresent(Double.self, forKey: .averagePowerWatts)
        normalizedPowerWatts = try c.decodeIfPresent(Double.self, forKey: .normalizedPowerWatts)
        peakPowerWatts = try c.decodeIfPresent(Int.self, forKey: .peakPowerWatts)
        powerTSS = try c.decodeIfPresent(Double.self, forKey: .powerTSS)
        intensityFactor = try c.decodeIfPresent(Double.self, forKey: .intensityFactor)
        variabilityIndex = try c.decodeIfPresent(Double.self, forKey: .variabilityIndex)
        ftpAtTimeOfSession = try c.decodeIfPresent(Int.self, forKey: .ftpAtTimeOfSession)
        strokeCount = try c.decodeIfPresent(Int.self, forKey: .strokeCount)
        averageSplitSecPer500m = try c.decodeIfPresent(Double.self, forKey: .averageSplitSecPer500m)
        dragFactor = try c.decodeIfPresent(Int.self, forKey: .dragFactor)
        workoutFeeling = try c.decodeIfPresent(Int.self, forKey: .workoutFeeling)
        workoutFeelingNote = try c.decodeIfPresent(String.self, forKey: .workoutFeelingNote)
        analysisSnapshot = try c.decodeIfPresent(WorkoutAnalysisSnapshot.self, forKey: .analysisSnapshot)
        partialDataReason = c.optionalValue(PartialDataReason.self, .partialDataReason)
        recoveredAt = try c.decodeIfPresent(Date.self, forKey: .recoveredAt)
        extrapolatedTRIMP = try c.decodeIfPresent(Double.self, forKey: .extrapolatedTRIMP)
        extrapolationConfidence = try c.decodeIfPresent(Double.self, forKey: .extrapolationConfidence)
        extrapolationRouteName = try c.decodeIfPresent(String.self, forKey: .extrapolationRouteName)
        extrapolationRouteFromAppleHealth = c.optionalValue(Bool.self, .extrapolationRouteFromAppleHealth)
        recognizedRouteName = try c.decodeIfPresent(String.self, forKey: .recognizedRouteName)
        recognizedRouteFromAppleHealth = c.optionalValue(Bool.self, .recognizedRouteFromAppleHealth)
        weatherSnapshot = try c.decodeIfPresent(WorkoutWeatherSnapshot.self, forKey: .weatherSnapshot)
    }

    /// The stored sport. A value this build does not know (a sport added by a
    /// newer build) reads as `.run`, the app's default sport, and is logged,
    /// instead of failing the decode and dropping the whole session; an
    /// absent sport still throws.
    private static func decodedSport(from c: KeyedDecodingContainer<CodingKeys>) throws -> Sport {
        let raw = try c.decode(String.self, forKey: .sport)
        guard let sport = Sport(rawValue: raw) else {
            debugLog("[WorkoutMetadata] Unknown sport '\(raw)' from another build; reading it as run", level: .warning)
            return .run
        }
        return sport
    }

    /// The stored sport string when it is not a `Sport` this build knows.
    private static func unrecognizedSport(in c: KeyedDecodingContainer<CodingKeys>) -> String? {
        guard let raw = c.optionalValue(String.self, .sport) else { return nil }
        return Sport(rawValue: raw) == nil ? raw : nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try encodeRouteAndSamples(into: &c)
        try encodeLoadMetrics(into: &c)
        try encodePowerMetrics(into: &c)
        try encodeContext(into: &c)
    }

    /// Sport, route geometry, and the per-tick sample series.
    private func encodeRouteAndSamples(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
        try c.encode(unrecognizedSportRawValue ?? sport.rawValue, forKey: .sport)
        try c.encodeIfPresent(gpsPolyline, forKey: .gpsPolyline)
        try c.encodeIfPresent(gpsFixTimes, forKey: .gpsFixTimes)
        try c.encodeIfPresent(gpsSegmentStarts, forKey: .gpsSegmentStarts)
        try c.encodeIfPresent(distanceMeters, forKey: .distanceMeters)
        try c.encodeIfPresent(distanceSource, forKey: .distanceSource)
        try c.encodeIfPresent(routeFromAppleHealth, forKey: .routeFromAppleHealth)
        try c.encodeIfPresent(elevationFromAppleHealth, forKey: .elevationFromAppleHealth)
        try c.encodeIfPresent(elevationGainMeters, forKey: .elevationGainMeters)
        try c.encodeIfPresent(elevationLossMeters, forKey: .elevationLossMeters)
        try c.encodeIfPresent(splits, forKey: .splits)
        try c.encodeIfPresent(laps, forKey: .laps)
        try c.encodeIfPresent(liveMarkers, forKey: .liveMarkers)
        try c.encodeIfPresent(pauseSpans, forKey: .pauseSpans)
        try c.encodeIfPresent(activeSeconds, forKey: .activeSeconds)
        try c.encodeIfPresent(samples, forKey: .samples)
        try c.encodeIfPresent(healthKitHROffsets, forKey: .healthKitHROffsets)
        try c.encodeIfPresent(pedometerOffsets, forKey: .pedometerOffsets)
        try c.encodeIfPresent(sensorTrace, forKey: .sensorTrace)
    }

    /// Cardiac drift, efficiency and the HR-based load scores.
    private func encodeLoadMetrics(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encodeIfPresent(hrrSamples, forKey: .hrrSamples)
        try c.encodeIfPresent(decouplingPercent, forKey: .decouplingPercent)
        try c.encodeIfPresent(efficiencyFactor, forKey: .efficiencyFactor)
        try c.encodeIfPresent(luciaTRIMP, forKey: .luciaTRIMP)
        try c.encodeIfPresent(activeKilocalories, forKey: .activeKilocalories)
        try c.encodeIfPresent(maxHeartRateFromAppleHealth, forKey: .maxHeartRateFromAppleHealth)
        try c.encodeIfPresent(bodyWeightFromAppleHealth, forKey: .bodyWeightFromAppleHealth)
    }

    /// Power-meter derived metrics, plus the rowing-specific set.
    private func encodePowerMetrics(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encodeIfPresent(hrTSS, forKey: .hrTSS)
        try c.encodeIfPresent(metLoad, forKey: .metLoad)
        try c.encodeIfPresent(averagePowerWatts, forKey: .averagePowerWatts)
        try c.encodeIfPresent(normalizedPowerWatts, forKey: .normalizedPowerWatts)
        try c.encodeIfPresent(peakPowerWatts, forKey: .peakPowerWatts)
        try c.encodeIfPresent(powerTSS, forKey: .powerTSS)
        try c.encodeIfPresent(intensityFactor, forKey: .intensityFactor)
        try c.encodeIfPresent(variabilityIndex, forKey: .variabilityIndex)
        try c.encodeIfPresent(ftpAtTimeOfSession, forKey: .ftpAtTimeOfSession)
        try c.encodeIfPresent(strokeCount, forKey: .strokeCount)
        try c.encodeIfPresent(averageSplitSecPer500m, forKey: .averageSplitSecPer500m)
    }

    /// Subjective feeling, recovery/partial-data provenance, route
    /// recognition, and the weather at the time of the workout.
    private func encodeContext(into c: inout KeyedEncodingContainer<CodingKeys>) throws {
        try c.encodeIfPresent(dragFactor, forKey: .dragFactor)
        try c.encodeIfPresent(workoutFeeling, forKey: .workoutFeeling)
        try c.encodeIfPresent(workoutFeelingNote, forKey: .workoutFeelingNote)
        try c.encodeIfPresent(effortTags, forKey: .effortTags)
        try c.encodeIfPresent(analysisSnapshot, forKey: .analysisSnapshot)
        try c.encodeIfPresent(partialDataReason, forKey: .partialDataReason)
        try c.encodeIfPresent(recoveredAt, forKey: .recoveredAt)
        try c.encodeIfPresent(extrapolatedTRIMP, forKey: .extrapolatedTRIMP)
        try c.encodeIfPresent(extrapolationConfidence, forKey: .extrapolationConfidence)
        try c.encodeIfPresent(extrapolationRouteName, forKey: .extrapolationRouteName)
        try c.encodeIfPresent(extrapolationRouteFromAppleHealth, forKey: .extrapolationRouteFromAppleHealth)
        try c.encodeIfPresent(recognizedRouteName, forKey: .recognizedRouteName)
        try c.encodeIfPresent(recognizedRouteFromAppleHealth, forKey: .recognizedRouteFromAppleHealth)
        // Written so the weather captured at finalize survives archiving:
        // heat tracking reads only this.
        try c.encodeIfPresent(weatherSnapshot, forKey: .weatherSnapshot)
    }
}
