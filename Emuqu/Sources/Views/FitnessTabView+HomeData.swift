// Loading the Fitness home's figures: the cached snapshot, pedometer and
// Apple Health activity, workout elevation, and the seven-day HRR means.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension FitnessTabView {
    /// First-load work for the tab. The cached snapshot paints instantly, the
    /// training-load warm is fire-and-forget, and the HealthKit aggregates are
    /// awaited last.
    /// `reloadInterruptedRecordings()` starts FIRST, before any `await` (its
    /// scan runs on a detached task and is not awaited here). It is a
    /// local archive read with no HealthKit or CoreMotion dependency, and it
    /// drives the card that tells a user their recording died. Queued after
    /// the awaits below, a slow HealthKit query — or a tab switch cancelling
    /// the `.task` mid-await — could stop it from ever appearing. The cheapest
    /// and most important readout does not queue behind the most expensive ones.
    func loadFitnessHomeData() async {
        paintCachedFitnessSnapshot()
        reloadInterruptedRecordings()
        // Warm the training-load cache so the inline
        // trajectory trend + Weekly TRIMP tile have data on the Fitness
        // home. Fire-and-forget (NOT awaited) so the tab's other
        // first-load work isn't serialized behind the 180-day fetch; the
        // inline trend fills reactively when the observable series lands.
        Task { await trainingCache.refresh() }
        // CMPedometer fallback (iPhone-only). Used when HK
        // hasn't authorized step / distance / flights reads yet,
        // or in dev builds without HK access.
        passiveSteps = await PedometerHistoryImporter.importRecent(days: 7)
        // HK aggregates (phone + watch + 3rd
        // party), workout-vs-passive split via time-windowing
        // recorded workouts. This is the data the pill + the
        // daily-activity card render off.
        await loadWorkoutElevationTotals()
    }

    /// Instant paint from the cached fitness snapshot so the elevation
    /// / activity pills aren't blank while the refresh below reconciles
    /// (and rewrites the cache). Additive — the live values overwrite. The
    /// today figures of an earlier day's snapshot are skipped.
    private func paintCachedFitnessSnapshot() {
        if let f = dependencies.storage.uiStateCache.fitness {
            weekWorkoutElevationMeters = f.weekElevationMeters
            guard f.day == Calendar.current.startOfDay(for: Date()) else { return }
            todayWorkoutElevationMeters = f.todayElevationMeters
            todayWorkoutAttribution = f.todayAttribution
        }
    }

    /// Sum elevation gain from today's and the past 7 days' recorded
    /// workouts. Lightweight loader (no rrSeries decode) so this
    /// stays cheap even on a large archive. Also loads HealthKit-
    /// aggregated daily totals (phone + watch + 3rd party) and
    /// computes today's workout-vs-passive split by time-windowing
    /// HK against each recorded workout.
    @MainActor
    func loadWorkoutElevationTotals() async {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard let weekAgo = cal.date(byAdding: .day, value: -7, to: today) else { return }
        let startedAt = Date()
        let archive = collector.archive
        let weekWorkoutIds = weekWorkoutSessionIds(archive: archive, since: weekAgo)
        async let workoutsTask: [HRVSession] = Task.detached(priority: .userInitiated) {
            weekWorkoutIds.compactMap { archive.retrieveLightweightOrLog($0, caller: "Fitness.elevation") }
        }.value
        // HK-aggregated daily activity (everywhere, all sources). 7 days; index 0 = today.
        async let activityTask = collector.healthKit.vitals.fetchDailyActivityAnswer(days: 7)
        let workouts = await workoutsTask
        let todaysWorkouts = workouts.filter { $0.startDate >= today }
        applyElevationTotals(workouts: workouts, todaysWorkouts: todaysWorkouts, weekAgo: weekAgo)
        applyCachedMeanHRR(workouts: workouts, archive: archive)
        applyDailyActivity(healthKit: await activityTask.compactMap(\.activity))
        await applyWorkoutAttribution(workouts: workouts, since: today)
        cacheFitnessDisplayState()
        logFitnessLoadTiming(count: weekWorkoutIds.count, startedAt: startedAt)
    }

    @MainActor
    private func applyElevationTotals(workouts: [HRVSession], todaysWorkouts: [HRVSession], weekAgo: Date) {
        todayWorkoutElevationMeters = todaysWorkouts
            .compactMap { $0.workoutMetadata?.elevationGainMeters }
            .reduce(0, +)
        weekWorkoutElevationMeters = workouts
            .filter { $0.startDate >= weekAgo }
            .compactMap { $0.workoutMetadata?.elevationGainMeters }
            .reduce(0, +)
    }

    /// Compute the "Mean HRR@1m" tile here, off the
    /// render path, reusing the sessions just decrypted above. Reproduces
    /// computeMeanHRR1m exactly — same entry filter (withinDays(entry.date, 7)
    /// & workout), same drop source, same average — but pulls each session from
    /// the already-decrypted set (the elevation window is a superset of the HRR
    /// window) and only falls back to a fresh decrypt if one is missing. Back
    /// on @MainActor here, so withinDays/entries are safe to touch.
    @MainActor
    private func applyCachedMeanHRR(workouts: [HRVSession], archive: SessionArchive) {
        let workoutById = Dictionary(workouts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var readings: [HRRSample] = []
        for entry in archive.store.entries where entry.sessionType == .workout && withinDays(entry.date, 7) {
            let session = workoutById[entry.sessionId]
                ?? archive.retrieveLightweightOrLog(entry.sessionId, caller: "fitness.summary.hrr")
            if let one = session?.workoutMetadata?.hrrSamples?.bestAtOneMinute {
                readings.append(one)
            }
        }
        meanHRR1m7d = HRRWeekMeans(oneMinuteReadings: readings)
    }

    /// HealthKit's daily totals, or the phone pedometer's days when HealthKit
    /// reported no steps for the whole week while the pedometer counted some.
    /// HealthKit answers a denied read with an empty result, so all-zero days
    /// are what a denied step/distance/flights read looks like; without this
    /// the card shows 0 steps instead of the pedometer fallback.
    @MainActor
    /// `healthKit` holds the days Apple Health answered for: a day it did
    /// not answer is hidden, not shown as zeros.
    private func applyDailyActivity(healthKit: [HealthKitManager.DailyActivity]) {
        let healthKitIsEmpty = healthKit.allSatisfy { $0.stepCount == 0 }
        let useFallback = healthKitIsEmpty && passiveSteps.contains { $0.stepCount > 0 }
        dailyActivityFromPedometer = useFallback
        dailyActivity = useFallback ? passiveSteps.map(dailyActivityFromPedometerDay) : healthKit
    }

    /// Workout-attribution split: query HK for the steps/distance/flights
    /// inside each part of today covered by a recorded workout — a workout
    /// that began before midnight counts from midnight, and overlapping
    /// workouts (an import duplicating a recording) are merged so no minute
    /// counts twice. The pill then shows "TOTAL · workout X / passive Y"
    /// where Y = total − X. A window Apple Health did not answer for leaves
    /// the share unknown ("—"), never 0.
    @MainActor
    private func applyWorkoutAttribution(workouts: [HRVSession], since dayStart: Date) async {
        let vitals = collector.healthKit.vitals
        var answers: [HealthKitManager.DayActivityAnswer] = []
        for (start, end) in mergedWorkoutWindows(workouts, since: dayStart, now: Date()) {
            answers.append(await vitals.activityAnswer(from: start, to: end))
        }
        todayWorkoutAttribution = WorkoutAttribution.total(of: answers)
        if todayWorkoutAttribution == nil {
            debugLog("[Fitness] Apple Health did not answer for today's workout windows — workout share shown as unknown", level: .warning)
        }
    }

    /// Cache the computed display state so the next tab-open paints instantly.
    @MainActor
    private func cacheFitnessDisplayState() {
        dependencies.storage.uiStateCache.setFitness(.init(
            todayElevationMeters: todayWorkoutElevationMeters,
            weekElevationMeters: weekWorkoutElevationMeters,
            todayAttributedSteps: todayWorkoutAttribution?.steps,
            todayAttributedDistanceMeters: todayWorkoutAttribution?.distanceMeters,
            todayAttributedFlights: todayWorkoutAttribution?.flights,
            day: Calendar.current.startOfDay(for: Date())
        ))
    }
}

// MARK: - File-scope helpers
//
// Kept out of FitnessTabView. Each names no member of the type, so none
// needs to be inside it. `private` at file scope is fileprivate; every call
// site is in this file.

/// Only the last week's WORKOUT sessions (picked from the in-memory index),
/// not the 50 most-recent of every type — elevation and attribution only
/// need this week's workouts.
@MainActor
private func weekWorkoutSessionIds(archive: SessionArchive, since weekAgo: Date) -> [UUID] {
    archive.store.entries
        .filter { $0.sessionType == .workout && $0.date >= weekAgo }
        .map { $0.sessionId }
}

/// The pedometer's day as a daily-activity total (floors ascended stand in
/// for HealthKit's flights climbed).
private func dailyActivityFromPedometerDay(_ day: PedometerHistoryImporter.DailySteps) -> HealthKitManager.DailyActivity {
    HealthKitManager.DailyActivity(
        date: day.date,
        stepCount: day.stepCount,
        distanceMeters: day.distanceMeters,
        flightsClimbed: day.floorsAscended
    )
}

/// The workouts' [start, end] windows clipped to start no earlier than
/// `dayStart`, sorted and with overlapping windows merged. A workout still
/// open (no end date) runs to `now`; empty windows are dropped.
private func mergedWorkoutWindows(_ workouts: [HRVSession], since dayStart: Date, now: Date) -> [(Date, Date)] {
    let clipped = workouts
        .map { (max($0.startDate, dayStart), $0.endDate ?? now) }
        .filter { $0.1 > $0.0 }
        .sorted { $0.0 < $1.0 }
    var merged: [(Date, Date)] = []
    for window in clipped {
        if let last = merged.last, window.0 <= last.1 {
            merged[merged.count - 1].1 = max(last.1, window.1)
        } else {
            merged.append(window)
        }
    }
    return merged
}

private func logFitnessLoadTiming(count: Int, startedAt: Date) {
    debugLog("[LaunchTiming] fitness load: \(count) workouts decrypted in \(Int(Date().timeIntervalSince(startedAt) * 1000))ms", level: .info)
}
