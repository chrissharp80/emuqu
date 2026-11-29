import Foundation

// The live record's interval-plan step (what it aims for and how much is
// left) and the workout's time so far in each α1 band.
extension WorkoutLiveNamespace {
    static let planDescription = """
    With an interval plan running: interval_step (step_number, total_steps, label, elapsed_sec, remaining_sec on a timed step; step_distance_m, \
    step_distance_covered_m and step_distance_remaining_m on a distance step; target_kind 'zone', 'hr_range', 'pace' or 'effort' with target_zone, \
    target_low_bpm and target_high_bpm, target_pace_sec_per_km or target_effort; next_step_label). With chest-strap α1: alpha1_band_seconds_so_far \
    (seconds_easy α1 ≥ 0.75, seconds_moderate_hard 0.50–0.75, seconds_very_hard < 0.50; ectopic-beat dips left out, as the workout report counts them).
    """

    /// The interval step under way, nil without a plan.
    static func intervalStepFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        guard let p = s.intervalProgress else { return [:] }
        var step: [String: FactValue] = [
            "step_number": .integer(p.currentStepNumber), "total_steps": .integer(p.totalSteps), "label": .string(p.currentStepLabel), "elapsed_sec": .integer(p.stepElapsedSec)
        ]
        step.merge(intervalStepExtras(p)) { current, _ in current }
        return ["interval_step": .record(step)]
    }

    static func intervalStepExtras(_ p: AssistantContext.LiveWorkoutSnapshot.IntervalProgressSnapshot) -> [String: FactValue] {
        var step: [String: FactValue] = [:]
        let integers: [(String, Int?)] = [
            ("remaining_sec", p.stepRemainingSec), ("target_zone", p.targetZone), ("target_low_bpm", p.targetLowBPM),
            ("target_high_bpm", p.targetHighBPM), ("target_pace_sec_per_km", p.targetPaceSecPerKm)
        ]
        for (key, value) in integers { if let value { step[key] = .integer(value) } }
        let doubles: [(String, Double?)] = [
            ("step_distance_m", p.stepDistanceMeters), ("step_distance_covered_m", p.stepCoveredMeters.map { $0.rounded() }),
            ("step_distance_remaining_m", p.stepRemainingMeters.map { $0.rounded() })
        ]
        for (key, value) in doubles { if let value { step[key] = .double(value) } }
        let strings: [(String, String?)] = [("target_kind", p.targetKind), ("target_effort", p.targetEffort), ("next_step_label", p.nextStepLabel)]
        for (key, value) in strings { if let value { step[key] = .string(value) } }
        return step
    }

    /// Seconds so far in each α1 band, counted as the workout report counts
    /// them; nil before any α1.
    static func alpha1BandFields(_ samples: [WorkoutSample]) -> [String: FactValue] {
        guard samples.contains(where: { $0.alpha1 != nil }) else { return [:] }
        let bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples))
        return ["alpha1_band_seconds_so_far": .record([
            "seconds_easy": .integer(bands.belowAT1), "seconds_moderate_hard": .integer(bands.between), "seconds_very_hard": .integer(bands.aboveAT2)
        ])]
    }
}
