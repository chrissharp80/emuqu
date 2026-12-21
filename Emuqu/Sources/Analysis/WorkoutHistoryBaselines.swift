// Cross-workout history baselines for the active workout's sport.

import Foundation

/// Cross-workout history baselines computed once from the user's
/// archived sessions matching the active workout's sport. Cheap
/// enough to recompute when needed but the recorder caches once at
/// workout start so per-tick `buildContext` calls don't re-iterate.
struct WorkoutHistoryBaselines: Equatable {
    let sport: Sport
    /// Distance-weighted average pace across the matched window.
    let avgPaceSecPerKm: Double?
    /// Sample-weighted average HR across matched workouts that
    /// captured HR samples.
    let avgHR: Double?
    /// Sample-weighted average α1 across matched workouts that
    /// captured α1.
    let avgAlpha1: Double?
    /// Number of matched workouts: the most recent `limit` of this sport,
    /// whether or not each one carried distance, HR or α1. Zero means no
    /// workout of the sport exists, not that none had data.
    let sampleCount: Int

    static let empty = WorkoutHistoryBaselines(
        sport: .run,
        avgPaceSecPerKm: nil,
        avgHR: nil,
        avgAlpha1: nil,
        sampleCount: 0
    )

    /// Build from an array of historical sessions. Filters to the
    /// matching sport, keeps the most-recent `limit` matches, then
    /// aggregates. Returns `.empty` (sampleCount = 0) when no
    /// matches exist so callers can branch on `count > 0` rather
    /// than handling nil.
    static func compute(
        from sessions: [HRVSession],
        sport: Sport,
        limit: Int = 30
    ) -> WorkoutHistoryBaselines {
        let matches = sessions
            .filter { $0.sessionType == .workout }
            .filter { $0.workoutMetadata?.sport == sport }
            .sorted { $0.startDate > $1.startDate }
            .prefix(limit)
        guard !matches.isEmpty else {
            return WorkoutHistoryBaselines(
                sport: sport, avgPaceSecPerKm: nil,
                avgHR: nil, avgAlpha1: nil, sampleCount: 0
            )
        }
        let sampleAverages = sampleWeightedAverages(Array(matches))
        return WorkoutHistoryBaselines(
            sport: sport,
            avgPaceSecPerKm: distanceWeightedPace(Array(matches)),
            avgHR: sampleAverages.hr,
            avgAlpha1: sampleAverages.alpha1,
            sampleCount: matches.count
        )
    }

    /// Total time over total distance (sec/km), so a long slow run doesn't
    /// count the same as a short fast one. Sessions too short to be meaningful
    /// are excluded from both sides of the ratio.
    private static func distanceWeightedPace(_ matches: [HRVSession]) -> Double? {
        var totalDist: Double = 0
        var totalDur: Double = 0
        for s in matches {
            guard let dist = s.workoutMetadata?.distanceMeters, dist > 100,
                  let dur = s.activeWorkoutSeconds, dur > 60 else { continue }
            totalDist += dist
            totalDur += dur
        }
        return totalDist > 100 ? (totalDur * 1_000.0 / totalDist) : nil
    }

    /// Mean HR and α1 across every sample in the matched sessions, so a longer
    /// session contributes proportionally more.
    private static func sampleWeightedAverages(_ matches: [HRVSession]) -> (hr: Double?, alpha1: Double?) {
        let samples = matches.flatMap { $0.workoutMetadata?.samples ?? [] }
        let hrs = samples.compactMap(\.heartRate).filter { $0 > 0 }.map(Double.init)
        let alphas = samples.compactMap(\.alpha1).filter { $0 > 0 }
        return (Self.mean(hrs), Self.mean(alphas))
    }

    private static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}
