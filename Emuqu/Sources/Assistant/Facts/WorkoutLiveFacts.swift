import CoreLocation
import Foundation

// `WorkoutLiveNamespace`: the live in-workout fact namespace. It shares no
// state with the historical workout resolver and answers different questions.

// MARK: - workout.live.* namespace
//
// Live-workout facts sourced from `LiveWorkoutBroker`. Distinct from
// `workout.*` (archived past-session lookups) because this has to be
// queryable MID-workout — the whole point is that the AI can answer
// "what's my pace right now?" or "should I back off?" using real
// numbers rather than hallucinating. `LiveWorkoutBroker` already
// expires snapshots > 12 s old so a workout that ended without a clean
// `clear()` won't mislead the model into thinking you're still going.
//
// Availability is `.alwaysAvailable` rather than gated on active-state
// so the tool is exposed to the model even when no workout is running —
// otherwise the model can't ask "is a workout in progress?" at all.
// When no snapshot exists, every field resolves to
// `.missing(.notRecorded)` with a human-readable "no workout active"
// detail, which the provider surfaces back to the user verbatim.
struct WorkoutLiveNamespace: FactNamespaceResolver {
    /// The registry dispatches on a key's first token, so the head token
    /// "workout" (shared with `WorkoutNamespace`) is what reaches these
    /// `workout.live.*` entries on the primary path.
    let namespace = "workout"
    let services: FactServices
    /// Needed by the per-route history baseline tool
    /// (`workout.live.route_history_baseline`) to look up past
    /// sessions tagged with the same `recognizedRouteName`.
    let archive: FactArchive

    var snapshot: AssistantContext.LiveWorkoutSnapshot? {
        services.liveWorkoutFeed.snapshot()
    }

    func missing(_ detail: String = "no workout active") -> FactValue {
        .missing(reason: .notRecorded, detail: detail)
    }

    /// Live training-load read for AI tool surfaces inside this
    /// namespace.
    ///
    /// **Routed through `TrainingLoadRegistry.live(from:)`**, NOT a
    /// separate code path reading
    /// `cache.sampleOn(today)` directly — because the daily-series
    /// EWMA replay can lag `cache.current` by up to ~4 s during cache
    /// refresh (see TrainingMetricsCache:184 detached task), a direct read
    /// returns a different number than the Dashboard during that
    /// window. Routing
    /// through the registry makes `workout.live.today_readiness`,
    /// `training.load.*`, and the Dashboard share one source of truth.
    func liveTrainingLoad() -> (atl: Double, ctl: Double, tsb: Double)? {
        guard let load = services.trainingMetrics.liveLoad else {
            return nil
        }
        return (load.atl, load.ctl, load.tsb)
    }

    /// Full snapshot rendered as a record so a single tool call returns
    /// everything the AI might want. The individual atomic keys below
    /// exist for models that prefer to minimise token usage.
    ///
    /// Serializer: one optional-unwrap per snapshot field.
    /// Same reasoning as `WorkoutAIContext.asFactSheet`; the per-section
    /// helpers below are field tables, not control flow.
    private func snapshotRecord() -> FactValue {
        guard let s = snapshot else { return missing() }
        var rec = Self.coreFields(s)
        rec.merge(Self.motionFields(s)) { current, _ in current }
        rec.merge(Self.trendFields(s)) { current, _ in current }
        rec.merge(Self.historicalFields(s)) { current, _ in current }
        rec.merge(readinessFields(s)) { current, _ in current }
        rec.merge(Self.zoneFields(s)) { current, _ in current }
        rec.merge(Self.racePredictionFields(s)) { current, _ in current }
        rec.merge(Self.groundAheadFields(s)) { current, _ in current }
        rec.merge(Self.placeFields(s)) { current, _ in current }
        rec.merge(Self.runSoFarFields(s)) { current, _ in current }
        rec.merge(Self.sessionStateFields(s)) { current, _ in current }
        rec.merge(Self.climbForecastFields(s)) { current, _ in current }
        rec.merge(Self.routeAheadFields(s)) { current, _ in current }
        rec.merge(Self.intervalStepFields(s)) { current, _ in current }
        rec.merge(Self.alpha1BandFields(services.liveWorkoutFeed.samples())) { current, _ in current }
        rec.merge(Self.withheldPedometerFields(s)) { _, withheld in withheld }
        return .record(rec)
    }

    /// In place of each reading the iPhone pedometer measured that this
    /// provider is not given, the reason (`AppleHealthWithheld`), so the
    /// model says it was not shared rather than that the user has not moved.
    static func withheldPedometerFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        guard let withheld = s.withheldPedometerReadings else { return [:] }
        var rec: [String: FactValue] = [:]
        if withheld.distanceFromPedometer { rec["distance_meters"] = AppleHealthWithheld.answer("The live distance") }
        if withheld.paceFromPedometer {
            rec["current_pace_sec_per_km"] = AppleHealthWithheld.answer("The live pace")
            rec["current_speed_m_per_s"] = AppleHealthWithheld.answer("The live speed")
        }
        if withheld.rowsIncludePedometer { rec["recent_split_paces_sec_per_km"] = AppleHealthWithheld.answer("The split paces") }
        return rec
    }

    /// From the user's past GPS workouts: the climb ahead they agree on
    /// (with the heart-rate rise it took) and the past passes over this spot.
    private static func groundAheadFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if let climb = s.historyClimbAhead {
            var climbRecord: [String: FactValue] = [
                "distance_to_start_meters": .double(climb.distanceMeters), "length_meters": .double(climb.lengthMeters),
                "gain_meters": .double(climb.gainMeters), "grade_percent": .double(climb.gradePercent), "past_passes": .integer(climb.passes)
            ]
            if let rise = climb.heartRateRise { climbRecord["past_hr_rise_bpm"] = .integer(rise) }
            if let peak = climb.peakHeartRate { climbRecord["past_peak_hr_bpm"] = .integer(peak) }
            rec["climb_ahead_from_past_workouts"] = .record(climbRecord)
        }
        if let visits = s.visitsHere { rec["this_spot_in_past_workouts"] = .record(visitsRecord(visits)) }
        if let threshold = s.thresholdHeartRate {
            rec["threshold_hr"] = .integer(threshold)
            rec["threshold_hr_is_estimate"] = .boolean(!(s.thresholdHeartRateIsUserSet ?? false))
        }
        return rec
    }

    private static func visitsRecord(_ visits: PlaceHistory.Visits) -> [String: FactValue] {
        var rec: [String: FactValue] = ["passes": .integer(visits.count), "latest_date": .date(visits.latestDate)]
        if let pace = visits.medianPaceSecPerKm { rec["median_pace_sec_per_km"] = .double(pace) }
        if let hr = visits.medianHeartRate { rec["median_hr_bpm"] = .integer(hr) }
        if let pace = visits.latestPaceSecPerKm { rec["latest_pace_sec_per_km"] = .double(pace) }
        if let hr = visits.latestHeartRate { rec["latest_hr_bpm"] = .integer(hr) }
        return rec
    }

    /// Always-present identity, timing, and strap/HR state.
    private static func coreFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "sport": .string(s.sport), "elapsed_sec": .integer(s.elapsedSeconds),
            "session_started_at": .date(s.sessionStartAt), "snapshot_at": .date(s.snapshotAt),
            "strap_connected": .boolean(s.strapConnected), "beat_count": .integer(s.beatCount),
            "distance_meters": .double(s.distanceMeters), "step_count": .integer(s.stepCount),
            "elevation_gain_meters": .double(s.elevationGainMeters),
            "user_max_hr": .integer(s.userMaxHR), "peak_hr": .integer(s.peakHR),
            "alpha1_band": .string(s.alpha1Band), "alpha1_status": .string(s.alpha1Status),
            "gps_fix_count": .integer(s.gpsFixCount), "units_preference": .string(s.unitsPreference),
            "recent_split_paces_sec_per_km": .list(s.recentSplitPaces.map { .double($0) })
        ]
        if let hr = s.heartRate { rec["hr"] = .integer(hr) }
        if let cad = s.cadenceStepsPerMin { rec["cadence_spm"] = .double(cad) }
        if let a1 = s.alpha1 { rec["alpha1"] = .double(a1) }
        if let r2 = s.alpha1FitQualityR2 { rec["alpha1_fit_r2"] = .double(r2) }
        if let silent = s.strapSilentSec { rec["strap_silent_sec"] = .double(silent) }
        return rec

    }

    /// Position, pace, power, and terrain.
    private static func motionFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if let acc = s.gpsAccuracyMeters { rec["gps_accuracy_meters"] = .double(acc) }
        if let pace = s.currentPaceSecPerKm { rec["current_pace_sec_per_km"] = .double(pace) }
        if let speed = s.currentSpeedMS { rec["current_speed_m_per_s"] = .double(speed) }
        if let power = s.powerWatts { rec["power_watts"] = .integer(power) }
        if let mets = s.currentMETs { rec["current_mets"] = .double(mets) }
        if let lat = s.currentLatitude { rec["latitude"] = .double(lat) }
        if let lon = s.currentLongitude { rec["longitude"] = .double(lon) }
        if let alt = s.currentAltitudeMeters { rec["altitude_meters"] = .double(alt) }
        if let hdg = s.currentHeadingDegrees { rec["heading_degrees"] = .double(hdg) }
        if let grade = s.currentGradePercent { rec["grade_percent"] = .double(grade) }
        if let zone = s.targetZone { rec["target_zone"] = .integer(zone) }
        return rec
    }

    /// Live trend deltas (mid-workout self-comparison).
    /// These match the keys the AI sees in voice mode's fact sheet so a user
    /// who flips chat ↔ voice gets the same numbers.
    private static func trendFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if let d = s.reverseSplitDeltaSecPerKm { rec["reverse_split_delta_sec_per_km"] = .double(d) }
        if let d = s.liveHRDriftPercent { rec["hr_drift_percent"] = .double(d) }
        if let d = s.aerobicDecouplingPercent { rec["aerobic_decoupling_percent"] = .double(d) }
        if let d = s.cadenceDriftSpm { rec["cadence_drift_spm"] = .double(d) }
        if let gap = s.gradeAdjustedPaceSecPerKm { rec["grade_adjusted_pace_sec_per_km"] = .double(gap) }
        if !s.recentSplitGradeAdjustedPaces.isEmpty {
            rec["recent_split_grade_adjusted_paces_sec_per_km"] = .list(s.recentSplitGradeAdjustedPaces.map { .double($0) })
        }
        if let fade = s.projectedMinutesUntilFade { rec["projected_minutes_until_fade"] = .double(fade) }
        return rec
    }

    /// Cross-workout historical baselines (sport-matched).
    private static func historicalFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        guard s.historicalSportSampleCount > 0 else { return [:] }
        var rec: [String: FactValue] = [
            "historical_sport_sample_count": .integer(s.historicalSportSampleCount)
        ]
        if let p = s.historicalSportAvgPaceSecPerKm { rec["historical_sport_avg_pace_sec_per_km"] = .double(p) }
        if let h = s.historicalSportAvgHR { rec["historical_sport_avg_hr"] = .double(h) }
        if let a = s.historicalSportAvgAlpha1 { rec["historical_sport_avg_alpha1"] = .double(a) }
        return rec
    }

    /// Today's readiness for "push or back off" framing.
    ///
    /// `recovery_score` / `training_readiness` stay frozen at workout start —
    /// those values represent the SCORE the user saw before pressing Start,
    /// which is the right anchor for the framing.
    ///
    /// ATL / CTL / TSB use LIVE values from TrainingMetricsCache so they match
    /// the Dashboard (mixing frozen + live numbers in the
    /// same conversation produces wildly swinging TSB readings —
    /// -9 → -17 → -29 across consecutive turns in one user's transcript —
    /// because some AI tool calls hit the frozen snapshot here while others
    /// hit the live `training.load.tsb` resolver). The forecasts beside them
    /// are seeded from that same live load, so no record pairs today's TSB
    /// with a forecast from the start-of-workout load; only without a live
    /// load do the snapshot's start-time forecasts stand in.
    private func readinessFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if let r = s.todayRecoveryScore { rec["today_recovery_score"] = .double(r) }
        if let r = s.todayTrainingReadiness { rec["today_training_readiness"] = .double(r) }
        guard let live = liveTrainingLoad() else {
            return rec.merging(Self.startForecastFields(s)) { _, new in new }
        }
        rec["today_atl"] = .double(live.atl)
        rec["today_ctl"] = .double(live.ctl)
        rec["today_tsb"] = .double(live.tsb)
        return rec.merging(Self.liveForecastFields(atl: live.atl, ctl: live.ctl)) { _, new in new }
    }

    /// The recorder's formulas (`WorkoutSessionLifecycle+StartBaselines`
    /// trainingProjection, `liveRecoveryHoursNeeded`) applied to the live load:
    /// a stay-the-course day (ATL as the day's load) for tomorrow's TSB, a
    /// rest forecast for days until fresh.
    private static func liveForecastFields(atl: Double, ctl: Double) -> [String: FactValue] {
        let tomorrow = TrainingLoadProjection.project(startingATL: atl, startingCTL: ctl, dailyTrimp: atl, horizonDays: 1).first?.tsb
        var rec: [String: FactValue] = [:]
        rec["projected_days_until_fresh"] = TrainingLoadProjection.daysUntilFresh(currentATL: atl, currentCTL: ctl).map { .integer($0) }
        rec["projected_tsb_tomorrow_steady_state"] = tomorrow.map { .double($0) }
        rec["recovery_hours_needed"] = RecoveryTimeEstimate.hoursFromTrainingLoad(atl: atl, ctl: ctl).map { .double($0) }
        return rec
    }

    /// The forecasts the recorder froze at workout start, for when there is
    /// no live load to seed them from.
    private static func startForecastFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        rec["projected_days_until_fresh"] = s.projectedDaysUntilFresh.map { .integer($0) }
        rec["projected_tsb_tomorrow_steady_state"] = s.projectedTSBTomorrowSteadyState.map { .double($0) }
        rec["recovery_hours_needed"] = s.recoveryHoursNeeded.map { .double($0) }
        return rec
    }

    /// Time-in-zone — only emitted when there's HR data behind it.
    private static func zoneFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        let total = s.zone1Sec + s.zone2Sec + s.zone3Sec + s.zone4Sec + s.zone5Sec
        guard total > 0 else { return [:] }
        var rec: [String: FactValue] = [
            "zone1_sec": .integer(s.zone1Sec),
            "zone2_sec": .integer(s.zone2Sec),
            "zone3_sec": .integer(s.zone3Sec),
            "zone4_sec": .integer(s.zone4Sec),
            "zone5_sec": .integer(s.zone5Sec)
        ]
        if let dom = s.dominantZone { rec["dominant_zone"] = .integer(dom) }
        return rec
    }

    private static func racePredictionFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if let r = s.predictedRaceTime5KSec { rec["predicted_race_time_5k_sec"] = .double(r) }
        if let r = s.predictedRaceTime10KSec { rec["predicted_race_time_10k_sec"] = .double(r) }
        if let r = s.predictedRaceTimeHalfSec { rec["predicted_race_time_half_marathon_sec"] = .double(r) }
        if let r = s.predictedRaceTimeMarathonSec { rec["predicted_race_time_marathon_sec"] = .double(r) }
        return rec
    }

    var entries: [FactEntry] {
        sensorEntries + derivedEntries
    }

    /// Raw per-tick sensor readings from the live snapshot.
    private var sensorEntries: [FactEntry] {
        [
            workoutLiveStateEntries,
            workoutLivePaceEntries,
            workoutLiveAlpha1Entries,
            workoutLiveOutputEntries
        ]
        .flatMap { $0 }
    }

    private var workoutLiveStateEntries: [FactEntry] {
        [
            workoutLiveActiveEntry,
            workoutLiveSnapshotEntry,
            workoutLiveSportEntry,
            workoutLiveElapsedSecEntry
        ]
    }

    private var workoutLivePaceEntries: [FactEntry] {
        [
            workoutLiveHrEntry,
            workoutLivePaceSecPerKmEntry,
            workoutLiveSpeedMPerSEntry,
            workoutLiveDistanceMetersEntry
        ]
    }

    private var workoutLiveAlpha1Entries: [FactEntry] {
        [
            workoutLiveAlpha1Entry,
            workoutLiveAlpha1BandEntry,
            workoutLiveAlpha1StatusEntry
        ]
    }

    private var workoutLiveOutputEntries: [FactEntry] {
        [
            workoutLiveCadenceSpmEntry,
            workoutLiveElevationGainMetersEntry,
            workoutLivePowerWattsEntry,
            workoutLiveLocationEntry,
            segmentLookbackEntry
        ]
    }

    private var workoutLiveActiveEntry: FactEntry {
        .fixed(
            key: "workout.live.active",
            description: "Whether a workout is currently being recorded. Check this first before calling other workout.live.* facts.",
            valueType: "Bool"
        ) {
            .boolean(self.snapshot != nil)
        }
    }

    private var workoutLiveSnapshotEntry: FactEntry {
        .fixed(
            key: "workout.live.snapshot",
            description: Self.snapshotDescription + " " + Self.planDescription,
            valueType: "Record"
        ) {
            self.snapshotRecord()
        }
    }

    private var workoutLiveSportEntry: FactEntry {
        .fixed(
            key: "workout.live.sport",
            description: "Sport of the currently active workout (run, walk, bike, etc.).",
            valueType: "String"
        ) {
            self.snapshot.map { .string($0.sport) } ?? self.missing()
        }
    }

    private var workoutLiveElapsedSecEntry: FactEntry {
        .fixed(
            key: "workout.live.elapsed_sec",
            description: "Seconds elapsed since the active workout started.",
            valueType: "Int"
        ) {
            self.snapshot.map { .integer($0.elapsedSeconds) } ?? self.missing()
        }
    }

    private var workoutLiveHrEntry: FactEntry {
        .fixed(
            key: "workout.live.hr",
            description: "Current heart rate in bpm. Comes from the chest strap when connected, Apple Watch otherwise. Nil when no HR source is active.",
            valueType: "Int"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return s.heartRate.map { .integer($0) } ?? self.missing("no HR sample yet")
        }
    }

    private var workoutLivePaceSecPerKmEntry: FactEntry {
        .fixed(
            key: "workout.live.pace_sec_per_km",
            description: "Current pace in seconds per kilometre: the value on the workout screen and the Watch. From the foot pod when it reports speed, else GPS Doppler speed when the fix is accurate, else trailing 10-30 s distance. Nil while paused, slower than 1.8 km/h, or not yet measured.",
            valueType: "Double"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            if s.withheldPedometerReadings?.paceFromPedometer == true { return AppleHealthWithheld.answer("The live pace") }
            return s.currentPaceSecPerKm.map { .double($0) } ?? self.missing("pace not yet resolvable")
        }
    }

    private var workoutLiveSpeedMPerSEntry: FactEntry {
        .fixed(
            key: "workout.live.speed_m_per_s",
            description: "Current speed in metres per second; the speed workout.live.pace_sec_per_km is computed from.",
            valueType: "Double"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            if s.withheldPedometerReadings?.paceFromPedometer == true { return AppleHealthWithheld.answer("The live speed") }
            return s.currentSpeedMS.map { .double($0) } ?? self.missing("speed not yet resolvable")
        }
    }

    private var workoutLiveDistanceMetersEntry: FactEntry {
        .fixed(
            key: "workout.live.distance_meters",
            description: "Total distance covered in the active workout, in metres.",
            valueType: "Double"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            if s.withheldPedometerReadings?.distanceFromPedometer == true { return AppleHealthWithheld.answer("The live distance") }
            return .double(s.distanceMeters)
        }
    }

    private var workoutLiveAlpha1Entry: FactEntry {
        .fixed(
            key: "workout.live.alpha1",
            description: """
            Current DFA α1 (short-range detrended-fluctuation exponent), rolling 2-minute window with artifact filtering. \
            ≥ 0.75 = below the aerobic threshold (the replicated finding); 0.50–0.75 = moderate-to-hard; < 0.50 = very hard. \
            Do not call values under 0.50 "above the anaerobic threshold": that second-threshold association is weaker \
            and less consistently reproduced.
            """,
            valueType: "Double"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return s.alpha1.map { .double($0) } ?? self.missing("no current α1 — " + s.alpha1Status)
        }
    }

    private var workoutLiveAlpha1BandEntry: FactEntry {
        .fixed(
            key: "workout.live.alpha1_band",
            description: """
                The workout screen's α1 badge label: 'Easy' (α1 ≥ 0.75), 'Threshold' (0.50–0.75), 'Very Hard' (< 0.50), or '—' whenever there is no current α1 (see workout.live.alpha1_status). For what an α1 value means \
                physiologically, use the wording in workout.live.alpha1.
                """,
            valueType: "String"
        ) {
            self.snapshot.map { .string($0.alpha1Band) } ?? self.missing()
        }
    }

    private var workoutLiveAlpha1StatusEntry: FactEntry {
        .fixed(
            key: "workout.live.alpha1_status",
            description: """
                Why α1 is / isn't visible, as an English status code. Values: 'ok', 'warming up (N %)', 'strap silent for N s', 'fit failed', 'signal too noisy (N % corrected)'. When the user asks why their α1 reading isn't updating, give \
                exactly this reason in the user's language — don't invent another.
                """,
            valueType: "String"
        ) {
            self.snapshot.map { .string($0.alpha1Status) } ?? self.missing()
        }
    }

    private var workoutLiveCadenceSpmEntry: FactEntry {
        .fixed(
            key: "workout.live.cadence_spm",
            description: "Current cadence in steps per minute.",
            valueType: "Double"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return s.cadenceStepsPerMin.map { .double($0) } ?? self.missing("cadence not yet resolvable")
        }
    }

    private var workoutLiveElevationGainMetersEntry: FactEntry {
        .fixed(
            key: "workout.live.elevation_gain_meters",
            description: "Cumulative elevation gain in metres since the workout started (barometer-smoothed).",
            valueType: "Double"
        ) {
            self.snapshot.map { .double($0.elevationGainMeters) } ?? self.missing()
        }
    }

    private var workoutLivePowerWattsEntry: FactEntry {
        .fixed(
            key: "workout.live.power_watts",
            description: "Current power in watts from the connected power source: a Stryd-class foot pod (running power), a Concept2 PM5 rower or an FTMS bike trainer. Missing when none is connected or it has not reported yet.",
            valueType: "Int"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            return s.powerWatts.map { .integer($0) } ?? self.missing("no power reading — no foot pod, rower or bike trainer power source connected")
        }
    }

    private var workoutLiveLocationEntry: FactEntry {
        .fixed(
            key: "workout.live.location",
            description: "Current GPS position + heading + grade. Returns lat / lon / altitude_meters / heading_degrees / grade_percent (the road's grade where the user is now, negative downhill) when a fix is available.",
            valueType: "Record"
        ) {
            guard let s = self.snapshot else { return self.missing() }
            guard let lat = s.currentLatitude, let lon = s.currentLongitude else {
                return self.missing("no GPS fix")
            }
            var rec: [String: FactValue] = [
                "latitude": .double(lat),
                "longitude": .double(lon)
            ]
            if let alt = s.currentAltitudeMeters { rec["altitude_meters"] = .double(alt) }
            if let hdg = s.currentHeadingDegrees { rec["heading_degrees"] = .double(hdg) }
            if let grade = s.currentGradePercent { rec["grade_percent"] = .double(grade) }
            if let acc = s.gpsAccuracyMeters { rec["accuracy_meters"] = .double(acc) }
            return .record(rec)
        }
    }

    // Past workouts that passed the live GPS position. The in-flight
    // workout itself is excluded by `sessionStartAt`.
    private var segmentLookbackEntry: FactEntry {
        .fixedAsync(
            key: "workout.live.segment_lookback_at_current_position",
            description: Self.segmentLookbackDescription,
            valueType: "List"
        ) { await self.resolveWorkoutLiveSegmentLookbackAtCurrentPosition() }
    }

    /// The archive scan (up to 120 index entries and 30 GPS-track decodes)
    /// runs off the main actor: it is asked for mid-workout, while the main
    /// actor drives the recorder's tick loop.
    @MainActor
    private func resolveWorkoutLiveSegmentLookbackAtCurrentPosition() async -> FactValue {
        guard let s = self.snapshot else { return self.missing() }
        guard let lat = s.currentLatitude, let lon = s.currentLongitude else {
            return self.missing("no GPS fix yet")
        }
        let radius: Double = 50
        let activeStart = s.sessionStartAt
        let matches = await Task.detached(priority: .userInitiated) {
            self.lookbackMatches(near: CLLocation(latitude: lat, longitude: lon), radius: radius, excluding: activeStart)
        }.value
        guard !matches.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no past workouts passed within \(Int(radius))m of the current position")
        }
        return .list(matches.map { Self.comparedWithNow($0, live: s) })
    }

    /// The shared segment lookup, leaving out the in-flight session by
    /// start-date match.
    nonisolated private func lookbackMatches(near target: CLLocation, radius: Double, excluding activeStart: Date) -> [FactValue] {
        SegmentPointSampler.matches(in: archive, near: target, radius: radius) {
            abs($0.date.timeIntervalSince(activeStart)) > 1.0
        }
    }

    private static let segmentLookbackDescription = """
    [ACTION-FREE] At the user's CURRENT live-workout GPS position, looks back across the 30 most recent finished GPS workouts and returns past pace + HR + power + cadence + altitude at that exact spot. Single call. Use when the \
    user asks 'how am I doing here vs last time' / 'what was my heart rate at this corner last Tuesday' / 'am I faster than I was on this hill before'. Returns a list of records: { date, sport, distance_to_point_m, offset_sec_at_point?, \
    pace_sec_per_km_at_point?, hr_bpm_at_point?, power_watts_at_point?, cadence_spm_at_point?, altitude_m_at_point?, alpha1_at_point?, seconds_ahead_of_then?, hr_bpm_vs_then?, \
    pace_sec_per_km_vs_then? }: the last three compare today with that pass (seconds_ahead_of_then is positive when today reached this spot sooner; the others are today minus then), so 'am I ahead of last time' is \
    answered from them. Default radius 50 m; not user-tunable here (the live snapshot already knows where the user \
    is). Returns notRecorded when no GPS fix yet, no live workout active, or no past workout passed near the current position.
    """
}
