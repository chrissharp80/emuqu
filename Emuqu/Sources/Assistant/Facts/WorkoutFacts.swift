import CoreLocation
import CoreMotion
import Foundation
import os

// The archived-workout `workout.*` namespace: by-date and by-ordinal
// lookups, period lists and totals, HRR and power per workout. The live
// `workout.live.*` facts are in `WorkoutLiveFacts.swift`.

// MARK: - workout.* namespace
//
// Individual-workout lookups. The `session.*` namespace already exposes
// full session records; this namespace adds a few narrower convenience
// facts that the model commonly asks for without having to pull the full
// record and index into it.

struct WorkoutNamespace: FactNamespaceResolver {
    let namespace = "workout"
    let services: FactServices
    let archive: FactArchive

    /// The FTPs a workout's load is scored with.
    var loadAnchors: TrainingLoadPrecedence.FTPAnchors { .current(services.settings) }

    func workoutEntries() -> [SessionArchiveEntry] {
        archive.entries
            .filter { $0.sessionType == .workout }
            .sorted { $0.date > $1.date }
    }

    /// How every single-workout lookup's argument picks its workout
    /// (`WorkoutSelector`), stated once for all their descriptions.
    static let selectorSentence = """
        The argument picks the workout: yyyy-MM-dd (the latest started that local day), yyyy-MM-dd,sport such as 2026-03-03,run \
        (that day's run, not the evening walk), yyyy-MM-dd,N or yyyy-MM-dd,sport,N (the Nth started that day, 1 = the first), \
        or a workout id (workout.by_id, other_workout_ids_that_day).
        """

    func sessionByOrdinal(_ n: Int) -> HRVSession? {
        let entries = workoutEntries()
        guard n >= 0, n < entries.count else { return nil }
        return archive.retrieveLightweightOrLog(entries[n].sessionId)
    }

    func workoutAvailability() -> Availability {
        let entries = workoutEntries()
        guard !entries.isEmpty,
              let earliest = entries.map(\.date).min(),
              let latest = entries.map(\.date).max()
        else { return .unavailable }
        return Availability(hasData: true, validRange: earliest ... latest, lastUpdated: latest)
    }

    /// Workouts in the period named by `raw`. Same vocabulary as
    /// `walks.list($period)` etc. (`PeriodParser`) so the AI doesn't have
    /// to learn two different period grammars. An unknown period gives [];
    /// callers reject it first with `PeriodParser.invalidPeriod`.
    func entriesInPeriod(_ raw: String, now: Date) -> [SessionArchiveEntry] {
        guard let interval = PeriodParser.interval(for: raw, now: now) else { return [] }
        return workoutEntries().filter { interval.containsBeforeEnd($0.date) }
    }

    /// Single-call composite snapshot of a workout — TRIMP, hrTSS,
    /// decoupling, EF, IF, time-in-α1-regime per zone, AT1 crossing,
    /// dominant α1 band + HR zone, calories, calorie rate, VAM,
    /// grade-adjusted pace, relative-effort label, recognized route,
    /// elevation loss. Shared by `workout.most_recent.snapshot` and
    /// `workout.deep_dive.by_date($date)` so both return the same shape.
    static func deepDiveRecord(for session: HRVSession) -> FactValue {
        let meta = session.workoutMetadata
        var record: [String: FactValue] = [
            "session_id": .string(session.id.uuidString),
            "date": .from(session.startDate),
            "sport": .from(meta?.sport.displayName)
        ]
        record.merge(present(metadataFields(meta))) { current, _ in current }
        record.merge(present(snapshotFields(meta?.analysisSnapshot))) { current, _ in current }
        return .record(record)
    }

    /// Drop the absent entries. Every field in the two tables below is
    /// present-or-absent with no other logic, so a per-field `if let` would be
    /// forty branches expressing one rule. Stating the rule once keeps the
    /// tables lists, and a missing key still means "we do not have this"
    /// rather than a null the model has to interpret.
    private static func present(_ pairs: [(String, FactValue?)]) -> [String: FactValue] {
        var out: [String: FactValue] = [:]
        for (key, value) in pairs {
            out[key] = value
        }
        return out
    }

    /// Fields carried directly on the workout metadata.
    ///
    /// `partial_data_reason` maps the optional enum rather than its
    /// `?.rawValue`: that yields a non-optional String, and String is a
    /// Collection — so `.map` would map over its *characters* and hand back
    /// `[FactValue]`.
    ///
    /// Elevation loss is the one field with a real condition: zero is a
    /// measurement, not a descent, and reporting it invites the model to
    /// narrate a flat run as having lost no height.
    private static func metadataFields(_ meta: WorkoutMetadata?) -> [(String, FactValue?)] {
        [
            ("trimp", meta?.luciaTRIMP.map(FactValue.double)),
            ("hr_tss", meta?.hrTSS.map(FactValue.double)),
            ("decoupling_percent", meta?.decouplingPercent.map(FactValue.double)),
            // False when the pace changed between the halves: the percent is
            // then no cardiac-drift reading (`decouplingMeasuresDrift`).
            ("decoupling_measures_drift", meta.flatMap { $0.decouplingPercent == nil ? nil : FactValue.boolean($0.decouplingMeasuresDrift) }),
            ("efficiency_factor", meta?.efficiencyFactor.map(FactValue.double)),
            ("intensity_factor", meta?.intensityFactor.map(FactValue.double)),
            ("variability_index", meta?.variabilityIndex.map(FactValue.double)),
            ("recognized_route", meta?.recognizedRouteName.map(FactValue.string)),
            ("partial_data_reason", meta?.partialDataReason.map { FactValue.string($0.rawValue) }),
            ("elevation_loss_meters", meta?.elevationLossMeters.flatMap { $0 > 0 ? FactValue.double($0) : nil })
        ]
    }

    /// Fields derived at analysis time and frozen on the snapshot.
    private static func snapshotFields(_ snap: WorkoutAnalysisSnapshot?) -> [(String, FactValue?)] {
        [
            ("seconds_in_easy_α1", snap?.secondsBelowAT1.map(FactValue.integer)),
            ("seconds_in_threshold_α1", snap?.secondsBetweenAT1AT2.map(FactValue.integer)),
            ("seconds_in_hard_α1", snap?.secondsAboveAT2.map(FactValue.integer)),
            ("first_at1_crossing_offset_sec", snap?.firstAT1CrossingOffsetSec.map(FactValue.integer)),
            ("first_at1_crossing_hr", snap?.firstAT1CrossingHR.map(FactValue.integer)),
            ("dominant_α1_band", snap?.dominantAlpha1BandRaw.map(FactValue.string)),
            ("session_effort", snap?.effort.map { FactValue.string($0.band.label) }),
            ("dominant_hr_zone", snap?.dominantHRZone.map(FactValue.integer)),
            ("estimated_total_calories", snap?.estimatedTotalCalories.map(FactValue.double)),
            ("calorie_rate_per_hour", snap?.calorieRatePerHour.map(FactValue.double)),
            ("vam_meters_per_hour", snap?.vamMetersPerHour.map(FactValue.double)),
            ("grade_adjusted_pace_sec_per_km", snap?.gradeAdjustedPaceSecPerKm.map(FactValue.double)),
            ("relative_effort_label", snap?.relativeEffortLabel.map(FactValue.string))
        ]
    }

    var entries: [FactEntry] {
        lookupEntries + detailEntries + timelineEntries + alpha1Entries
    }

    /// By-date and by-ordinal record lookups, plus the history list/count facts.
    private var lookupEntries: [FactEntry] {
        return [
            workoutByDateDateEntry,
            workoutByIdIdEntry,
            // Workout history: answers "what workouts did I do this week?" and
            // "how many last month?" without one call per day.
            workoutListPeriodEntry,
            workoutCountPeriodEntry,
            workoutRecentPeriodEntry,
            workoutByOrdinalOrdinalEntry,
            workoutHrr1minDropByDateDateEntry,
            workoutHrr2minDropByDateDateEntry,
            workoutPowerAvgByDateDateEntry,
            workoutPowerNormalizedByDateDateEntry,
            workoutPowerPeakByDateDateEntry,
            workoutPowerTssByDateDateEntry,
            powerIntensityFactorByDateEntry,
            workoutPowerVariabilityByDateDateEntry
        ]
    }

    private var workoutByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.by_date($date)",
            paramExample: "2026-04-21",
            description: """
                Full workout record for a date: 'my run on March 3', 'the second workout that day', 'what did I do on Tuesday'. \(Self.selectorSentence) \
                When workouts_that_day is above 1, the day had others: name the sport or position, or read one by its id. duration_sec is active \
                time with pauses left out, as the workout card shows it; elapsed_sec is start to stop. \(SessionNamespace.workoutRecordFieldsSentence) \(RecordFields.sentence(WorkoutRecordFields.sameDayNames))
                """,
            availability: { self.workoutAvailability() },
            resolve: { param, tail in
                self.withWorkout(param) { SessionNamespace.field(of: self.workoutRecord(for: $0), tail: tail) }
            }
        )
    }

    private var workoutByIdIdEntry: FactEntry {
        .parameterized(
            pattern: "workout.by_id($id)",
            paramExample: "A43B2C4F-0000-4000-8000-000000000000",
            description: """
                Full workout record for a workout id (UUID): one specific workout when a day had several, or one named by another \
                record's id, other_workout_ids_that_day or a segment comparison. Every other single-workout lookup (timeline, deep_dive, \
                feeling, feeling_note, hrr, power) takes the same id in place of its date. Tail tokens reach any field. \
                \(SessionNamespace.workoutRecordFieldsSentence) \(RecordFields.sentence(WorkoutRecordFields.sameDayNames))
                """,
            availability: { self.workoutAvailability() },
            resolve: { param, tail in
                guard UUID(uuidString: param) != nil else {
                    return .missing(reason: .invalidParameter, detail: "expected a workout UUID, got '\(param.prefix(40))'")
                }
                return self.withWorkout(param) { SessionNamespace.field(of: self.workoutRecord(for: $0), tail: tail) }
            }
        )
    }

    private var workoutListPeriodEntry: FactEntry {
        .parameterized(
            pattern: "workout.list($period)",
            paramExample: "last_7d",
            description: """
            List of ALL workouts in the period (any sport: walk, run, hike, bike, row, etc.), or of one sport with 'period,sport' (last_30d,run: \
            'my runs this month'). Each item is the workout record without splits and laps (split_count and lap_count say how many; read them with \
            workout.by_id or workout.by_date). Period vocabulary: \(Self.periodVocabulary). Use this for 'what workouts \
            did I do this week?' / 'show me my recent activity' / 'list workouts since X'. Compare to walks.list which is walk-only. \
            \(SessionNamespace.workoutRecordFieldsSentence) \(RecordFields.sentence(WorkoutRecordFields.sameDayNames))
            """,
            availability: { self.workoutAvailability() },
            resolve: { param, _ in self.resolveWorkoutList(param) }
        )
    }

    private func resolveWorkoutList(_ param: String) -> FactValue {
        withWorkoutsInPeriod(param) { _, sessions in
            let days = workoutsByDay()
            return .list(sessions.map { workoutListItem(for: $0, days: days) })
        }
    }

    /// The period forms `PeriodParser` reads, for the period lookups' descriptions.
    static let periodVocabulary = "today / yesterday / this_week / last_7d / last_week / last_14d / last_30d / last_month / last_90d / last_year / all_time / 2026 (a year) / 2026-02 (a month) / 2026-02-20 (a day) / 2026-02-01..2026-02-28 (a range) / since_2026-02-01"

    private var workoutCountPeriodEntry: FactEntry {
        .parameterized(
            pattern: "workout.count($period)",
            paramExample: "last_7d",
            description: """
            How many workouts the user did in the period, or of one sport with 'period,sport' (last_30d,run: 'how many runs this month'). \
            Cheap; call this first when you only need a count or to gate a list call. Period vocabulary same as workout.list.
            """,
            availability: { self.workoutAvailability() },
            resolve: { param, _ in self.workoutCount(param) }
        )
    }

    private var workoutRecentPeriodEntry: FactEntry {
        .parameterized(
            pattern: "workout.recent($period)",
            paramExample: "last_30d",
            description: Self.workoutRecentPeriodDescription,
            availability: { self.workoutAvailability() },
            resolve: { param, _ in self.resolveWorkoutRecentPeriod(param) }
        )
    }

    private func resolveWorkoutRecentPeriod(_ param: String) -> FactValue {
        withWorkoutsInPeriod(param) { filter, sessions in
            var record = periodTotals(filter.period, sessions: sessions)
            record.merge(periodPowerTotals(sessions, period: filter.period)) { _, new in new }
            record["sport_breakdown"] = .list(sportBreakdown(sessions))
            if let sport = filter.sport { record["sport"] = .string(sport.displayName) }
            addHardestWorkout(&record, sessions: sessions)
            return .record(record)
        }
    }

    private func periodTotals(_ param: String, sessions: [HRVSession]) -> [String: FactValue] {
        [
            "period": .string(param),
            "workout_count": .integer(sessions.count),
            "total_distance_m": .double(sessions.compactMap(\.workoutMetadata?.distanceMeters).reduce(0, +)),
            "total_trimp": .double(sessions.compactMap(\.workoutMetadata?.luciaTRIMP).reduce(0, +)),
            "total_hr_tss": .double(sessions.compactMap(\.workoutMetadata?.hrTSS).reduce(0, +))
        ]
    }

    // Power aggregates, so "how does this week's power compare to last
    // week's" is one call rather than a per-session loop over workout.list.
    private func periodPowerTotals(_ sessions: [HRVSession], period param: String) -> [String: FactValue] {
        let powerTssValues = sessions.compactMap(\.workoutMetadata?.powerTSS)
        let totalPowerTss = powerTssValues.reduce(0, +)
        let npValues = sessions.compactMap(\.workoutMetadata?.normalizedPowerWatts)
        let avgNP: Double? = npValues.isEmpty ? nil : npValues.reduce(0, +) / Double(npValues.count)
        let ifValues = sessions.compactMap(\.workoutMetadata?.intensityFactor)
        let maxIF = ifValues.max()
        let peakPowerValues = sessions.compactMap(\.workoutMetadata?.peakPowerWatts)
        let maxPeakPower = peakPowerValues.max()
        let powerCapableCount = sessions.filter { ($0.workoutMetadata?.powerTSS ?? 0) > 0 || ($0.workoutMetadata?.normalizedPowerWatts ?? 0) > 0 }.count
        return [
            // Power aggregates. Each is nil-aware:
            // if NO session in the period had power, the field
            // is .missing so the AI doesn't fabricate a zero.
            "power_capable_workout_count": .integer(powerCapableCount),
            "total_power_tss": powerTssValues.isEmpty ? .missing(reason: .notRecorded, detail: "no power-capable workouts in \(param)") : .double(totalPowerTss),
            "avg_normalized_power_w": avgNP.map { .double($0) } ?? .missing(reason: .notRecorded, detail: "no NP captured in \(param)"),
            "max_intensity_factor": maxIF.map { .double($0) } ?? .missing(reason: .notRecorded, detail: "no IF captured in \(param)"),
            "max_peak_power_w": maxPeakPower.map { .integer($0) } ?? .missing(reason: .notRecorded, detail: "no peak power captured in \(param)")
        ]
    }

    private func sportBreakdown(_ sessions: [HRVSession]) -> [FactValue] {
        var sportCounts: [String: Int] = [:]
        for s in sessions {
            let sport = s.workoutMetadata?.sport.displayName ?? "(unknown)"
            sportCounts[sport, default: 0] += 1
        }
        return sportCounts
            .sorted { $0.value > $1.value }
            .map { .record(["sport": .string($0.key), "count": .integer($0.value)]) }
    }

    /// Hardest = highest heart-rate TRIMP, among the workouts that have one;
    /// without any, there is no basis to call one the hardest.
    private func addHardestWorkout(_ record: inout [String: FactValue], sessions: [HRVSession]) {
        let hardest = sessions
            .filter { $0.workoutMetadata?.luciaTRIMP != nil }
            .max { ($0.workoutMetadata?.luciaTRIMP ?? 0) < ($1.workoutMetadata?.luciaTRIMP ?? 0) }
        guard let h = hardest else {
            record["hardest_workout"] = .missing(reason: .notRecorded, detail: "no workout in the period has heart-rate TRIMP")
            return
        }
        record["hardest_workout"] = .record([
            "date": .string(FactValue.localISO8601(h.startDate)),
            "sport": .from(h.workoutMetadata?.sport.displayName),
            "trimp": .from(h.workoutMetadata?.luciaTRIMP),
            "hr_tss": .from(h.workoutMetadata?.hrTSS),
            "distance_m": .from(h.workoutMetadata?.distanceMeters),
            // Power on the hardest workout answers the follow-up
            // "what was the power on that one?".
            "power_tss": .from(h.workoutMetadata?.powerTSS),
            "normalized_power_w": .from(h.workoutMetadata?.normalizedPowerWatts),
            "intensity_factor": .from(h.workoutMetadata?.intensityFactor)
        ])
    }

    private static let workoutRecentPeriodDescription = """
    Aggregate summary across the period: total workouts, total distance (m), total TRIMP (heart-rate TRIMP from the app's own recordings — CTL/ATL and training.load.trimp.by_date use the power-aware load and include \
    HealthKit-only workouts, so the totals differ), total hrTSS, total power-TSS, average normalized power (W), max intensity factor, max peak power (W), count of power-capable workouts, \
    sport breakdown (count per sport), hardest workout (highest heart-rate TRIMP) with date + sport + power. Use this for 'how have I been training?' / 'show me my last month's training summary' / 'how does my power this week compare to \
    last week' — one tool call answers most weekly/monthly review questions including power. 'period,sport' (last_30d,run) sums one sport only. \
    Fields: period, sport (when one is named), workout_count, total_distance_m, total_trimp, total_hr_tss, power_capable_workout_count, total_power_tss, \
    avg_normalized_power_w, max_intensity_factor, max_peak_power_w, sport_breakdown, hardest_workout.
    """

    private var workoutByOrdinalOrdinalEntry: FactEntry {
        .parameterized(
            pattern: "workout.by_ordinal($ordinal)",
            paramExample: "0",
            description: "Workout by recency index from the archive (0 = most recent, 1 = previous, …). \(SessionNamespace.workoutRecordFieldsSentence) \(RecordFields.sentence(WorkoutRecordFields.sameDayNames))",
            availability: { self.workoutAvailability() },
            resolve: { param, tail in self.resolveByOrdinal(param, tail: tail) }
        )
    }

    private func resolveByOrdinal(_ param: String, tail: FactKey?) -> FactValue {
        do throws(FactArgumentError) {
            let n = try FactNumericArgument.ordinal.integer(param)
            guard let session = sessionByOrdinal(n) else { return .missing(reason: .notRecorded, detail: "session not found") }
            return SessionNamespace.field(of: workoutRecord(for: session), tail: tail)
        } catch {
            return error.factValue
        }
    }

    private var workoutHrr1minDropByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.hrr_1min_drop.by_date($date)",
            paramExample: "2026-04-21",
            description: "1-minute heart rate recovery drop (bpm) for a workout on a given date. Best-of-provenance (strap > Watch > HealthKit). Measured from the heart rate at Stop and returned as a number; with user.settings.hrr_from_peak on, a workout that kept its peak returns {drop_bpm, measured_from: peak, peak_hr_bpm, graded_against_12_bpm: false} instead. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { Self.oneMinuteDrop(self.shownHRR($0.workoutMetadata)) }
            }
        )
    }

    private var workoutHrr2minDropByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.hrr_2min_drop.by_date($date)",
            paramExample: "2026-04-21",
            description: "2-minute heart rate recovery drop (bpm) for a workout on a given date, measured from the same reference as its 1-minute drop. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { Self.twoMinuteDrop(self.shownHRR($0.workoutMetadata)) }
            }
        )
    }

    private var workoutPowerAvgByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.power.avg.by_date($date)",
            paramExample: "2026-04-21",
            description: "Average power (watts) for a workout on a given date. Recorded when a power source was connected: a power-capable foot pod, a Concept2 PM5 rower or an FTMS bike trainer. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { session in
                    return .from(session.workoutMetadata?.averagePowerWatts, detail: "no power data captured")
                }
            }
        )
    }

    private var workoutPowerNormalizedByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.power.normalized.by_date($date)",
            paramExample: "2026-04-21",
            description: "Normalized power (watts) for a workout on a given date — 4th-root-mean-4th-power smoothing, TrainingPeaks convention. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { session in
                    return .from(session.workoutMetadata?.normalizedPowerWatts, detail: "no power data captured")
                }
            }
        )
    }

    private var workoutPowerPeakByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.power.peak.by_date($date)",
            paramExample: "2026-04-21",
            description: "Peak instantaneous power (watts) observed during a workout on a given date. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { session in
                    return .from(session.workoutMetadata?.peakPowerWatts, detail: "no power data captured")
                }
            }
        )
    }

    private var workoutPowerTssByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.power.tss.by_date($date)",
            paramExample: "2026-04-21",
            description: "Power-based training load for a workout on a given date: (NP/FTP)² × duration_hours × 100, Coggan's power model. 100 = 1 hour at FTP. Requires the user to have set their FTP for the workout's sport. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { session in
                    return session.workoutMetadata?.powerTSS.map(FactValue.double)
                        ?? Self.ftpMetricMissing(session.workoutMetadata, skipped: "power-based training load")
                }
            }
        )
    }

    private var powerIntensityFactorByDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.power.intensity_factor.by_date($date)",
            paramExample: "2026-04-21",
            description: "Intensity Factor (IF) for a workout on a given date. NP / FTP. 1.00 = at-threshold for the duration; > 1.05 sustained is unsustainable; < 0.75 is recovery / endurance pace. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { session in
                    return session.workoutMetadata?.intensityFactor.map(FactValue.double)
                        ?? Self.ftpMetricMissing(session.workoutMetadata, skipped: "intensity factor")
                }
            }
        )
    }

    /// The workout's readings shown from the reference Settings has now.
    private func shownHRR(_ meta: WorkoutMetadata?) -> [HRRSample]? {
        meta?.hrrReadings(shownFrom: services.settings.hrrBaseline)
    }

    private static func oneMinuteDrop(_ samples: [HRRSample]?) -> FactValue {
        dropValue(samples?.bestAtOneMinute, detail: "no 1-min HRR sample captured")
    }

    /// A 2-minute reading taken after the heart rate rose again is no
    /// recovery reading (`roseAfterFirstMinute`), so it comes as a record
    /// that says so.
    private static func twoMinuteDrop(_ samples: [HRRSample]?) -> FactValue {
        guard let samples, samples.roseAfterFirstMinute, let two = samples.bestAtTwoMinutes else {
            return dropValue(samples?.bestAtTwoMinutes, detail: "no 2-min HRR sample captured")
        }
        return .record([
            "drop_bpm": .integer(two.shownDrop),
            "heart_rate_bpm": .integer(two.hr),
            "heart_rate_rose_after_first_minute": .boolean(true),
            "is_recovery_reading": .boolean(false)
        ])
    }

    /// The drop in bpm. A drop shown from the workout's peak comes as a
    /// record that says so, so it is never read against the 12 bpm
    /// convention, which is measured from the heart rate at Stop.
    private static func dropValue(_ sample: HRRSample?, detail: String) -> FactValue {
        guard let sample else { return .missing(reason: .notRecorded, detail: detail) }
        guard sample.measuredFrom == .peak else { return .integer(sample.drop) }
        return .record([
            "drop_bpm": .integer(sample.shownDrop),
            "measured_from": .string(HRRBaseline.peak.rawValue),
            "peak_hr_bpm": .integer(sample.referenceHR),
            "graded_against_12_bpm": .boolean(false)
        ])
    }

    /// Why an FTP-based figure is absent: no power was recorded, or the
    /// workout's sport has no FTP (not set, or a sport without one).
    private static func ftpMetricMissing(_ meta: WorkoutMetadata?, skipped: String) -> FactValue {
        guard meta?.normalizedPowerWatts != nil else {
            return .missing(reason: .notRecorded, detail: "no power data captured")
        }
        return .missing(reason: .notRecorded, detail: "no FTP for this workout's sport (not set, or the sport has none) — \(skipped) skipped")
    }

    private var workoutPowerVariabilityByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "workout.power.variability.by_date($date)",
            paramExample: "2026-04-21",
            description: "Variability Index (VI) for a workout on a given date. NP / Avg Power. ~1.00 = perfectly steady (TT, flat course); > 1.10 = real surges (intervals, rolling terrain). Tells the user whether their NP came from a steady push or from spikes. \(Self.selectorSentence)",
            availability: { self.workoutAvailability() },
            resolve: { param, _ in
                self.withWorkout(param) { session in
                    return .from(session.workoutMetadata?.variabilityIndex, detail: "no power data captured")
                }
            }
        )
    }
}

extension DateInterval {
    /// Whether `date` is in the period: on or after `start` and before
    /// `end`, so a period ending at today's start (`yesterday`) leaves
    /// today out.
    func containsBeforeEnd(_ date: Date) -> Bool {
        start <= date && date < end
    }
}
