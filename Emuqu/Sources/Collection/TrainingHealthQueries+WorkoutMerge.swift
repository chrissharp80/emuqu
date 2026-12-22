// One list of workouts from Apple Health and the archive: duplicates from
// several sources collapsed, and the archive's own workouts taking precedence.

import CoreLocation
import Foundation
import HealthKit
import os

extension TrainingHealthQueries {
    /// Deduplicate workouts that cover the same physical session.
    ///
    /// Workouts are taken in start order; each one not yet absorbed starts a
    /// cluster, and a later workout starting before it ends joins the
    /// cluster when either rule holds (`collapseDuplicates`):
    ///   1. Same type, starting within 5 minutes of it, and their spans
    ///      intersect (two separate same-type workouts — an aborted start,
    ///      then the real one — do not intersect and stay apart).
    ///   2. Time ranges overlapping by >= 60 % of the shorter workout,
    ///      whatever the type or start gap — which catches the case where
    ///      Emuqu exports a session as (say) Walk and Apple's
    ///      auto-detection or a paired Watch writes a parallel HKWorkout
    ///      labelled Run for the SAME physical activity, and copies whose
    ///      starts drifted apart.
    ///
    /// The cluster keeps the copy with the richest data (precomputed load >
    /// HR > maxHR > calories).
    nonisolated static func deduplicateWorkouts(_ workouts: [HealthKitManager.WorkoutSummary]) -> [HealthKitManager.WorkoutSummary] {
        guard workouts.count > 1 else { return workouts }
        let sorted = workouts.sorted { $0.date < $1.date }
        var result: [HealthKitManager.WorkoutSummary] = []
        var consumed = Set<Int>()
        for i in sorted.indices where !consumed.contains(i) {
            result.append(collapseDuplicates(from: i, in: sorted, consumed: &consumed))
        }
        return result
    }

    /// Absorb every later workout that covers the same physical session into
    /// the one starting at `i`, returning whichever copy carries the richest data.
    ///
    /// The scan runs over every workout that starts before the anchor ends,
    /// the only ones whose spans can intersect it, however far their start
    /// drifted: a session and its own HealthKit back-fill whose starts do not
    /// align, or an imported GPX track of a long hike and the app's own
    /// recording of it started an hour in, are one session by time overlap,
    /// not by how close their starts are. Same-type near-starts still merge on the
    /// tight 5-min rule (when their spans intersect); drifted or
    /// differently-typed copies merge only on a STRONG span overlap (≥60% of
    /// the shorter), which won't fuse two genuinely distinct back-to-back
    /// workouts.
    ///
    /// Every candidate is measured against the cluster's first workout, not
    /// against whichever copy currently scores best, so which workouts join
    /// does not depend on the order richer copies turn up in.
    nonisolated private static func collapseDuplicates(from i: Int, in sorted: [HealthKitManager.WorkoutSummary], consumed: inout Set<Int>) -> HealthKitManager.WorkoutSummary {
        let anchor = sorted[i]
        var best = anchor
        for j in (i + 1) ..< sorted.count where !consumed.contains(j) {
            let other = sorted[j]
            guard other.date < endDate(of: anchor) else { break }
            let gap = other.date.timeIntervalSince(anchor.date)
            guard isSameSession(anchor, other, startGap: gap) else { continue }
            consumed.insert(j)
            best = preferred(best, other)
        }
        return best
    }

    /// Which of two copies of one session counts. Copies that each cover
    /// most of the other are the same recording, and the richer one wins;
    /// a copy nested in a longer one covers only part of the training (a
    /// recording started an hour into an imported hike), so the longer one
    /// counts, as `yields` decides between the archive and Health.
    nonisolated private static func preferred(
        _ current: HealthKitManager.WorkoutSummary, _ other: HealthKitManager.WorkoutSummary
    ) -> HealthKitManager.WorkoutSummary {
        guard coversMostOfBoth(current, other) else {
            return other.durationMinutes > current.durationMinutes ? other : current
        }
        return workoutDataScore(other) > workoutDataScore(current) ? other : current
    }

    /// Merge workouts with the H10 ARCHIVE authoritative for anything the app
    /// recorded. The app's own recordings carry the strap-derived
    /// load (hrTSS / continuous Banister TRIMP integrated off the RR series).
    /// HealthKit is consulted ONLY to pick up training the app did NOT record
    /// (a workout done on another app / device). So keep EVERY archive workout
    /// and add only HealthKit workouts that don't overlap one in time.
    ///
    /// Why: HealthKit's copy of an H10 session is a DEGRADED duplicate — Apple's
    /// arithmetic-mean HR (higher than the strap's RR-harmonic mean), no RR — and
    /// re-scoring it through the Banister exponential over-inflates load: an H10
    /// walk of true load ~54/85 surfaced as ~113 in CTL/ATL. The strap wins by
    /// construction, so there is no "which copy scores higher" tie-break to get
    /// wrong. This is the ONE place archive-vs-HealthKit precedence lives, so the
    /// live-metrics builder and the historical-series builder can't diverge.
    nonisolated static func mergeArchiveAuthoritative(
        archive: [HealthKitManager.WorkoutSummary],
        healthKit: [HealthKitManager.WorkoutSummary],
        additional: [HealthKitManager.WorkoutSummary] = []
    ) -> [HealthKitManager.WorkoutSummary] {
        // Drop any HealthKit workout that strongly overlaps an archive workout —
        // it's the same session we already hold with strap precision. `overlaps`
        // requires ≥60% of the shorter session's span, so genuinely separate
        // external training (e.g. a ride logged only in Strava at another time)
        // is kept. Two exceptions, where the Health workout is the better
        // record of the training (`yields`): an archive workout counted only
        // from its index entry, and a strap recording that covers only part
        // of a longer Health workout.
        let authoritative = archive.filter { workout in
            !healthKit.contains { yields(workout, to: $0) }
        }
        let externalHealthKit = healthKit.filter { hk in
            !authoritative.contains { overlaps($0, hk) }
        }
        // Among the KEPT set, external copies can still duplicate each other
        // (Strava + Apple's auto-detected copy of the same un-recorded ride) —
        // collapse those with the normal dedup. Archive workouts don't duplicate
        // each other, and no HealthKit twin of an archive workout remains.
        return deduplicateWorkouts(authoritative + externalHealthKit + additional)
    }

    /// Rule 1 or rule 2 of `deduplicateWorkouts`.
    nonisolated private static func isSameSession(
        _ a: HealthKitManager.WorkoutSummary,
        _ b: HealthKitManager.WorkoutSummary,
        startGap: TimeInterval
    ) -> Bool {
        let sameTypeNearStart = a.workoutType == b.workoutType && startGap <= 300 && intersectionSeconds(a, b) > 0
        return sameTypeNearStart || overlaps(a, b)
    }

    nonisolated private static func endDate(of w: HealthKitManager.WorkoutSummary) -> Date {
        w.date.addingTimeInterval(w.durationMinutes * 60.0)
    }

    /// Seconds two workouts' spans share; 0 or less when they are disjoint.
    nonisolated private static func intersectionSeconds(_ a: HealthKitManager.WorkoutSummary, _ b: HealthKitManager.WorkoutSummary) -> TimeInterval {
        min(endDate(of: a), endDate(of: b)).timeIntervalSince(max(a.date, b.date))
    }

    /// Overlap test: intersection >= 60 % of the shorter workout's duration.
    nonisolated private static func overlaps(_ a: HealthKitManager.WorkoutSummary, _ b: HealthKitManager.WorkoutSummary) -> Bool {
        let overlap = intersectionSeconds(a, b)
        guard overlap > 0 else { return false }
        let shorter = min(a.durationMinutes, b.durationMinutes) * 60.0
        guard shorter > 0 else { return false }
        return overlap / shorter >= 0.6
    }

    /// Whether the Health workout `hk` replaces `archived` in the load. An
    /// index estimate (its file could not be read) carries only a span and a
    /// mean heart rate, so Health's copy of the same session wins; the same
    /// session covers most of both spans, so a short walk Apple detected
    /// inside a long run does not stand in for the run. A strap recording
    /// started part-way through a longer Health workout covers only part of
    /// it, so the whole workout counts instead of the part.
    nonisolated private static func yields(_ archived: HealthKitManager.WorkoutSummary, to hk: HealthKitManager.WorkoutSummary) -> Bool {
        if coversMostOfBoth(archived, hk) { return archived.isIndexEstimate }
        return hk.durationMinutes > archived.durationMinutes && overlaps(archived, hk)
    }

    /// Intersection >= 60 % of the LONGER workout's duration, so each covers
    /// most of the other: the same session, not one nested in another.
    nonisolated private static func coversMostOfBoth(_ a: HealthKitManager.WorkoutSummary, _ b: HealthKitManager.WorkoutSummary) -> Bool {
        let longer = max(a.durationMinutes, b.durationMinutes) * 60.0
        guard longer > 0 else { return false }
        return intersectionSeconds(a, b) / longer >= 0.6
    }

    /// Score a workout by data richness for dedup tie-breaking.
    /// `precomputedLoad` is scored highest (8) so that
    /// when an HK workout and an archive workout describe the same
    /// session, the archive copy wins. The archive copy is the one
    /// carrying powerTSS via `preferredTrainingLoad`; without this
    /// bump, the HK copy could outscore it on averageHR + maxHR
    /// alone and the daily TRIMP builder would fall back to the
    /// HR-only Banister estimate even when power was recorded.
    nonisolated private static func workoutDataScore(_ workout: HealthKitManager.WorkoutSummary) -> Int {
        var score = 0
        if workout.precomputedLoad != nil { score += 8 }
        if workout.averageHR != nil { score += 4 }
        if workout.maxHR != nil { score += 2 }
        if workout.caloriesBurned != nil { score += 1 }
        return score
    }
}
