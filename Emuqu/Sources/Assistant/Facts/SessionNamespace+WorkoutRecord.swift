// The workout record workout.* and walks.* return: identity, load, effort,
// the analysis snapshot and HRR, and walking a key tail into it.

import Foundation

/// The workout record `workout.*` and `walks.*` return. It lives with the
/// session namespace because both walk a key tail the same way
/// (`SessionNamespace.field(of:tail:)`).
extension SessionNamespace {
    /// Full record for a workout — every persisted field the analysis
    /// snapshot captures, plus the core identity / timing fields. This is
    /// what the AI sees for `workout.by_date(X)`, `workout.list(P)` or
    /// `walks.hardest(P)` without a tail.
    static func fullRecord(for s: HRVSession?, ftp: TrainingLoadPrecedence.FTPAnchors) -> FactValue {
        guard let s else { return .missing(reason: .notRecorded, detail: "session not found") }
        let meta = s.workoutMetadata
        var record = identityFields(s, meta: meta)
        record.merge(loadFields(meta, ftp: ftp)) { current, _ in current }
        record.merge(analysisSnapshotFields(meta?.analysisSnapshot)) { current, _ in current }
        record.merge(effortFields(s, ftp: ftp)) { current, _ in current }
        record.merge(hrrFields(meta?.hrrSamples)) { current, _ in current }
        record.merge(workoutDetailFields(s, meta: meta)) { current, _ in current }
        return .record(record)
    }

    /// Identity, timing, and the shape of the effort. `duration_sec` is the
    /// active time the workout card shows and its pace is measured on
    /// (`WorkoutActiveTime`), pauses left out; `elapsed_sec` is start to
    /// stop, pauses included.
    private static func identityFields(_ s: HRVSession, meta: WorkoutMetadata?) -> [String: FactValue] {
        [
            "id": .string(s.id.uuidString),
            "date": .date(s.startDate),
            "sport": .from(meta?.sport.displayName),
            "duration_sec": .from(WorkoutActiveTime.seconds(metadata: meta, wallClock: s.duration).map { Int($0) }),
            "elapsed_sec": .from(s.duration.map { Int($0) }),
            "distance_m": .from(meta?.distanceMeters),
            "elevation_gain_m": .from(meta?.elevationGainMeters),
            "elevation_loss_m": .from(meta?.elevationLossMeters),
            "mean_hr_bpm": .from(s.meanHR.map { Int($0.rounded()) }),
            "max_hr_bpm": .from(meta?.samples?.compactMap(\.heartRate).max()),
            "recognized_route": .from(meta?.recognizedRouteName),
            "workout_feeling": .from(meta?.workoutFeeling),
            "workout_feeling_note": .from(meta?.workoutFeelingNote)
        ]
    }

    /// `load` is the preferred (power-first) number
    /// the AI should anchor on. `trimp` and `hr_tss` stay exposed
    /// for back-compat / debugging, but `load` + `load_source`
    /// is the canonical pair, scored under the FTPs `ftp` and on the TSS
    /// scale (a stored TRIMP placed on it), so `load` compares across
    /// sessions whatever their source.
    private static func loadFields(_ meta: WorkoutMetadata?, ftp: TrainingLoadPrecedence.FTPAnchors) -> [String: FactValue] {
        let load = meta?.preferredTrainingLoad(ftp: ftp, heartRate: WorkoutLoadRestingHR.anchors)
        return [
            "load": .from(load?.value),
            "load_source": .from(load?.source.rawValue),
            "trimp": .from(meta?.luciaTRIMP),
            "hr_tss": .from(meta?.hrTSS),
            "power_tss": .from(meta?.powerTSS),
            "decoupling_percent": .from(meta?.decouplingPercent),
            "decoupling_measures_drift": .from(meta.flatMap { $0.decouplingPercent == nil ? nil : $0.decouplingMeasuresDrift }),
            "efficiency_factor": .from(meta?.efficiencyFactor),
            "average_power_w": .from(meta?.averagePowerWatts),
            "normalized_power_w": .from(meta?.normalizedPowerWatts),
            "peak_power_w": .from(meta?.peakPowerWatts.map(Double.init))
        ]
    }

    /// What the session is called and its "how you did" text, as the summary
    /// shows them.
    private static func effortFields(_ s: HRVSession, ftp: TrainingLoadPrecedence.FTPAnchors) -> [String: FactValue] {
        guard let snapshot = s.workoutMetadata?.analysisSnapshot else { return [:] }
        let load = s.workoutMetadata?.preferredTrainingLoad(ftp: ftp, heartRate: WorkoutLoadRestingHR.anchors)?.value
        let text = WorkoutAnalysisSnapshotBuilder.howYouDid(s, snapshot: snapshot, load: load)
        return ["session_effort": .from(snapshot.effort?.band.label), "how_you_did_narrative": .from(text.isEmpty ? nil : text)]
    }

    /// α1 / zones / splits pulled from the persisted analysis snapshot.
    private static func analysisSnapshotFields(_ snap: WorkoutAnalysisSnapshot?) -> [String: FactValue] {
        guard let snap else { return [:] }
        return [
            "alpha1_mean": .from(snap.alpha1Mean), "alpha1_max": .from(snap.alpha1Max),
            "alpha1_min": .from(snap.alpha1Min),
            "seconds_below_at1": .from(snap.secondsBelowAT1),
            "seconds_between_at1_at2": .from(snap.secondsBetweenAT1AT2),
            "seconds_above_at2": .from(snap.secondsAboveAT2),
            "first_at1_crossing_offset_sec": .from(snap.firstAT1CrossingOffsetSec),
            "first_at1_crossing_hr": .from(snap.firstAT1CrossingHR), "dominant_alpha1_band": .from(snap.dominantAlpha1BandRaw),
            "dominant_hr_zone": .from(snap.dominantHRZone),
            "dominant_hr_zone_percent": .from(snap.dominantHRZonePercent),
            "fastest_split_index": .from(snap.fastestSplitIndex),
            "fastest_split_pace_sec_per_km": .from(snap.fastestSplitPaceSecPerKm),
            "vam_m_per_hr": .from(snap.vamMetersPerHour),
            "calorie_rate_per_hr": .from(snap.calorieRatePerHour),
            "estimated_total_calories": .from(snap.estimatedTotalCalories),
            "stride_length_m": .from(snap.strideLengthMeters),
            "grade_adjusted_pace_sec_per_km": .from(snap.gradeAdjustedPaceSecPerKm)
        ]
    }

    /// Heart-rate recovery drops measured from the heart rate at Stop, with
    /// provenance on the 1-minute reading, and the same drops measured from
    /// the workout's peak when the workout kept it (recorded since the peak
    /// was stored). Which one the app shows is `user.settings.hrr_from_peak`.
    private static func hrrFields(_ hrr: [HRRSample]?) -> [String: FactValue] {
        var out: [String: FactValue] = [:]
        if let one = hrr?.bestAtOneMinute {
            out["hrr_1min_drop_bpm"] = .integer(one.drop)
            out["hrr_1min_source"] = .string(one.provenance.rawValue)
            if let peak = one.sessionPeakHR {
                out["hrr_1min_drop_from_peak_bpm"] = .integer(peak - one.hr)
                out["hrr_peak_hr_bpm"] = .integer(peak)
            }
        }
        if let two = hrr?.recoveryAtTwoMinutes {
            out["hrr_2min_drop_bpm"] = .integer(two.drop)
            if let peak = two.sessionPeakHR { out["hrr_2min_drop_from_peak_bpm"] = .integer(peak - two.hr) }
        } else if let two = hrr?.bestAtTwoMinutes {
            // Moving again after the first minute: the rate, not a drop.
            out["hrr_2min_heart_rate_bpm"] = .integer(two.hr)
            out["hrr_heart_rate_rose_after_first_minute"] = .boolean(true)
        }
        return out
    }

    /// Given an optional workout and a tail key like .alpha1.mean or
    /// .trimp, return that field's FactValue. When tail is nil, returns
    /// the full record (useful for small dumps).
    static func resolveSessionField(_ session: HRVSession?, tail: FactKey?, ftp: TrainingLoadPrecedence.FTPAnchors) -> FactValue {
        guard let session else { return .missing(reason: .notRecorded, detail: "session not found") }
        return field(of: fullRecord(for: session, ftp: ftp), tail: tail)
    }

    /// One step down the record: the field and how many tail tokens it used.
    /// Record keys are flat snake_case, so two tokens are first tried joined
    /// ("alpha1.mean" → "alpha1_mean"); then the token itself, then the
    /// conventional alias ("alpha1" → "alpha1_mean").
    nonisolated static func fieldStep(_ dict: [String: FactValue], tokens: [FactKey.Token], at index: Int) -> (value: FactValue, tokensUsed: Int)? {
        let name = tokens[index].name
        if index + 1 < tokens.count, let joined = dict[name + "_" + tokens[index + 1].name] {
            return (joined, 2)
        }
        guard let next = dict[name] ?? dict[name + "_mean"] else { return nil }
        return (next, 1)
    }
}
