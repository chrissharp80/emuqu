// A workout's route from Apple Health (the overlapping workout, its route
// series and pauses), and the passive walking/running distance over a window.

import CoreLocation
import Foundation
import HealthKit
import os

extension TrainingHealthQueries {
    /// Pull the full GPS route of the workout overlapping `[start, end]` from
    /// HealthKit — used to recover a route whose phone-side GPS died mid-
    /// session (e.g. an app crash). Prefers a workout recorded by ANOTHER
    /// source (the Apple Watch) over our own written copy, since ours only
    /// holds the truncated phone track. What Apple Health holds: the route,
    /// no route (no matching workout, no route series, no locations), or
    /// unanswered when any read failed or timed out, which the caller does
    /// not take for "no route".
    func fetchWorkoutRoute(from start: Date, to end: Date) async -> WorkoutRouteRead {
        guard access.isAvailable, end > start else { return .noRoute }
        switch await bestOverlappingWorkout(from: start, to: end) {
        case .unanswered: return .unanswered
        case .noWorkout: return .noRoute
        case let .found(workout):
            guard let route = await answeredRoute(for: workout) else { return .unanswered }
            return route.fixes.isEmpty ? .noRoute : .route(route)
        }
    }

    /// `fetchWorkoutRoute`'s answer.
    enum WorkoutRouteRead: Sendable {
        case route(SegmentedTrack)
        case noRoute
        case unanswered
    }

    /// `bestOverlappingWorkout`'s answer.
    enum OverlappingWorkoutRead: Sendable {
        case found(HKWorkout)
        case noWorkout
        case unanswered
    }

    /// Every GPS route of `workout` in time order, each its own segment, with
    /// a new segment across each of the workout's pauses (`pauseWindows`):
    /// a source that writes one route per recorded stretch, or stops
    /// recording through a pause, recorded nothing between them
    /// (`TrackSegments`). Empty for an indoor or route-less workout; nil when
    /// any route read failed or timed out, which is not the same as having no
    /// route, so a caller that keeps the result can try again later.
    func answeredRoute(for workout: HKWorkout) async -> SegmentedTrack? {
        guard let routes = await routeSeries(for: workout) else { return nil }
        var stretches: [[CLLocation]] = []
        for route in routes {
            guard let fixes = await routeLocations(route) else { return nil }
            stretches.append(fixes.sorted { $0.timestamp < $1.timestamp })
        }
        let joined = TrackSegments.joined(stretches)
        let ordered = TrackSegments.timeOrdered(joined.fixes, starts: joined.starts)
        return TrackSegments.breakingAtPauses(ordered, pauses: Self.pauseWindows(of: workout))
    }

    /// The routes oldest first, none when the app may not read them, or nil
    /// for any other error.
    nonisolated static func oldestFirst(_ routes: [HKWorkoutRoute]?, unlessFailed error: (any Error)?) -> [HKWorkoutRoute]? {
        if let error, !answersAsNone(error) {
            debugLog("[TrainingHealthQueries] Route series query failed: \(error.localizedDescription)", level: .warning)
            return nil
        }
        return (routes ?? []).sorted { $0.startDate < $1.startDate }
    }

    /// The spans `workout` was paused, by hand or automatically, from its
    /// pause and resume events. A pause never resumed runs to the end.
    nonisolated static func pauseWindows(of workout: HKWorkout) -> [ClosedRange<Date>] {
        let events = (workout.workoutEvents ?? []).map { (type: $0.type, at: $0.dateInterval.start) }
        return pauseWindows(events: events.sorted { $0.at < $1.at }, end: workout.endDate)
    }

    /// `pauseWindows(of:)` over time-ordered events.
    nonisolated static func pauseWindows(events: [(type: HKWorkoutEventType, at: Date)], end: Date) -> [ClosedRange<Date>] {
        var windows: [ClosedRange<Date>] = []
        var pausedAt: Date?
        for event in events {
            let resumes = event.type == .resume || event.type == .motionResumed
            if event.type == .pause || event.type == .motionPaused { pausedAt = pausedAt ?? event.at }
            if resumes, let start = pausedAt, event.at > start { windows.append(start ... event.at) }
            if resumes { pausedAt = nil }
        }
        if let start = pausedAt, end > start { windows.append(start ... end) }
        return windows
    }

    /// Best overlapping workout — prefers an external (Watch) source, and the
    /// one covering the most of `[start, end]` (the full recording, not a
    /// stub). Watch + phone start/stop rarely align to the second, so the
    /// query window is padded; a workout found only in the padding (a
    /// separate one that ended before the session or began after it) does
    /// not overlap the session and is never taken. Unanswered when the query
    /// failed or timed out.
    private func bestOverlappingWorkout(from start: Date, to end: Date) async -> OverlappingWorkoutRead {
        let pad: TimeInterval = 15 * 60
        let predicate = HKQuery.predicateForSamples(
            withStart: start.addingTimeInterval(-pad),
            end: end.addingTimeInterval(pad),
            options: []
        )
        let read: OverlappingWorkoutRead? = await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                resolve(Self.overlappingWorkoutRead(samples, unlessFailed: error, start: start, end: end))
            }
        }
        return read ?? .unanswered
    }

    /// The preferred overlapping workout (`preferredWorkout`); none when
    /// there is none or the app may not read workouts; unanswered (logged)
    /// for any other error.
    nonisolated static func overlappingWorkoutRead(
        _ samples: [HKSample]?, unlessFailed error: (any Error)?, start: Date, end: Date
    ) -> OverlappingWorkoutRead {
        if let error, !answersAsNone(error) {
            debugLog("[TrainingHealthQueries] Overlapping workout query failed: \(error.localizedDescription)", level: .warning)
            return .unanswered
        }
        return preferredWorkout((samples as? [HKWorkout]) ?? [], start: start, end: end).map(OverlappingWorkoutRead.found) ?? .noWorkout
    }

    nonisolated private static func preferredWorkout(_ workouts: [HKWorkout], start: Date, end: Date) -> HKWorkout? {
        let ownSource = HKSource.default()
        let usable = workouts.filter { $0.duration >= 60 && sessionOverlap($0, start: start, end: end) > 0 }
        let external = usable.filter { $0.sourceRevision.source != ownSource }
        let pool = external.isEmpty ? usable : external
        return pool.max { sessionOverlap($0, start: start, end: end) < sessionOverlap($1, start: start, end: end) }
    }

    /// Seconds of `workout` inside `[start, end]`; 0 or less when disjoint.
    nonisolated private static func sessionOverlap(_ workout: HKWorkout, start: Date, end: Date) -> TimeInterval {
        min(workout.endDate, end).timeIntervalSince(max(workout.startDate, start))
    }

    /// The workout's GPS route series, oldest first; empty when it has none.
    /// A workout can hold several (one per recorded stretch), and each is
    /// part of the route.
    /// Nil when the query failed or timed out.
    private func routeSeries(for workout: HKWorkout) async -> [HKWorkoutRoute]? {
        await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: HKSeriesType.workoutRoute(),
                predicate: HKQuery.predicateForObjects(from: workout),
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                resolve(Self.oldestFirst(samples as? [HKWorkoutRoute], unlessFailed: error))
            }
        }
    }

    /// Stream the route's CLLocations (delivered in batches). Nil when the
    /// query fails, or when HealthKit has not reported the last batch within
    /// `backgroundAggregateQueryTimeoutSec` — the bound the workout and
    /// route-series queries before it already have — so a route query that
    /// never reports done cannot hang the caller awaiting it.
    private func routeLocations(_ route: HKWorkoutRoute) async -> [CLLocation]? {
        await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            Self.routeQuery(route, resolve: resolve)
        }
    }

    /// `HKWorkoutRouteQuery` delivers locations in batches on an arbitrary
    /// queue and calls back repeatedly until `done`. A single lock owns the
    /// accumulator and the resolved flag, so batches accumulate atomically
    /// and `resolve` runs once with the whole route; an error resolves nil.
    nonisolated private static func routeQuery(
        _ route: HKWorkoutRoute,
        resolve: @escaping @Sendable ([CLLocation]?) -> Void
    ) -> HKQuery {
        let state = OSAllocatedUnfairLock(initialState: (accumulated: [CLLocation](), resumed: false))
        return HKWorkoutRouteQuery(route: route) { _, locs, done, error in
            if let error {
                debugLog("[TrainingHealthQueries] Route query failed: \(error.localizedDescription)", level: .warning)
                return resolve(answersAsNone(error) ? [] : nil)
            }
            guard let finished = Self.accumulateRouteBatch(state, locs: locs, done: done) else { return }
            resolve(finished)
        }
    }

    /// Non-nil exactly once: the full accumulation, on the batch that reports
    /// `done` first.
    nonisolated private static func accumulateRouteBatch(
        _ state: OSAllocatedUnfairLock<(accumulated: [CLLocation], resumed: Bool)>,
        locs: [CLLocation]?,
        done: Bool
    ) -> [CLLocation]? {
        state.withLock { state in
            if let locs { state.accumulated.append(contentsOf: locs) }
            guard done, !state.resumed else { return nil }
            state.resumed = true
            return state.accumulated
        }
    }

    /// Total walking/running distance (meters) logged by sources OTHER than
    /// this app over `[start, end]` — i.e. the Apple Watch / iPhone pedometer,
    /// which record distance continuously even without a started workout. This
    /// recovers the real distance of a workout whose GPS died mid-session: the
    /// movement was still counted. Excludes our own written samples so we don't
    /// double-count the (short) distance the app already wrote for the workout.
    /// Nil when the query failed or timed out, which is not the same as no
    /// distance.
    func fetchPassiveDistanceMeters(from start: Date, to end: Date) async -> Double? {
        guard access.isAvailable, end > start,
              let distType = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)
        else { return 0 }
        let predicate = Self.passiveDistancePredicate(from: start, to: end)
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKStatisticsQuery(
                quantityType: distType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, statistics, error in
                resolve(VitalsHealthQueries.activitySum(statistics, error: error, unit: .meter(), typeName: "passive distance"))
            }
        }
    }

    /// Samples inside `[start, end]` written by any source but this app.
    nonisolated private static func passiveDistancePredicate(from start: Date, to end: Date) -> NSPredicate {
        let timePredicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let notOwnSource = NSCompoundPredicate(
            notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: HKSource.default())
        )
        return NSCompoundPredicate(andPredicateWithSubpredicates: [timePredicate, notOwnSource])
    }
}
