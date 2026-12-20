import CoreLocation
import Foundation
import HealthKit
import os

// MARK: - Training Load & Fitness Data

extension TrainingHealthQueries {
    /// VO2max trend over the `days` days up to `referenceDate`. Returns
    /// (latest, oldestInWindow, sampleCount). Latest is the most-recent
    /// sample value; oldestInWindow is the earliest sample within the
    /// window so the caller (or AI) can compute change = latest -
    /// oldestInWindow. nil tuple when the user has zero samples. A past
    /// `referenceDate` (a reanalysis) reads the trend as it stood then.
    func fetchVO2MaxTrend(days: Int = 30, relativeTo referenceDate: Date = Date()) async -> (latest: Double, oldestInWindow: Double, sampleCount: Int)? {
        guard access.isAvailable, let vo2Type = HKTypes.quantity(.vo2Max) else { return nil }
        let windowStart = Calendar.current.date(byAdding: .day, value: -days, to: referenceDate) ?? referenceDate
        let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: referenceDate, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: true)
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: vo2Type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, _ in
                resolve(Self.vo2Trend(from: samples))
            }
        }
    }

    nonisolated private static func vo2Trend(from samples: [HKSample]?) -> (latest: Double, oldestInWindow: Double, sampleCount: Int)? {
        let vo2Unit = HKUnit(from: "ml/kg*min")
        let values = (samples ?? []).compactMap { ($0 as? HKQuantitySample)?.quantity.doubleValue(for: vo2Unit) }
        guard let latest = values.last, let oldest = values.first else { return nil }
        return (latest, oldest, values.count)
    }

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

    /// Fetch recent workouts (last N days)
    func fetchRecentWorkouts(days: Int = 7, relativeTo referenceDate: Date = Date()) async -> [HealthKitManager.WorkoutSummary] {
        await fetchWorkouts(days: days, relativeTo: referenceDate)
    }

    /// Shared implementation for fetching workouts over a given number of days.
    /// Both `fetchRecentWorkouts` and `fetchWorkoutsExtended` delegate here.
    ///
    /// The fetch window is anchored to START OF DAY for the oldest day we care
    /// about. Previous code used `referenceDate - N days`, which kept the same
    /// wall-clock time — so a 6 AM dashboard call missed any workout on day -N
    /// that happened after 6 AM, while a 9 PM call swept in most of it. The CTL
    /// EWMA then disagreed with itself between morning and evening dashboard
    /// openings on the same day. Anchoring to start-of-day -N gives a stable,
    /// full-day window.
    ///
    /// Bounded via the deadlock-backstop timeout (off the UI critical path).
    /// A failed or timed-out query reads as no workouts here; a caller that
    /// must tell the two apart uses `fetchWorkoutsExtendedIfAnswered`.
    private func fetchWorkouts(days: Int, relativeTo referenceDate: Date) async -> [HealthKitManager.WorkoutSummary] {
        await queryWorkouts(days: days, relativeTo: referenceDate) ?? []
    }

    /// The workouts of the last `days` days (`fetchWorkouts`), or nil when
    /// the query returned an error (the store locked or unavailable) or did
    /// not answer within the timeout. Without HealthKit on the device there
    /// is nothing to ask, and a query HealthKit refused because workouts were
    /// never authorized (or were denied) is an answer: both are no workouts
    /// rather than a failure, so the load is still built from the archive.
    ///
    /// Only other sources' workouts: what Emuqu exported to Apple Health is a
    /// copy of a session the archive holds (`mergeArchiveAuthoritative`), and
    /// it stays in Health after the session is trashed, trimmed or edited
    /// until it is deleted for good. Read back, a trashed workout still
    /// counted in the load, and the longer export of a trimmed one replaced
    /// the trimmed recording.
    private func queryWorkouts(days: Int, relativeTo referenceDate: Date) async -> [HealthKitManager.WorkoutSummary]? {
        guard access.isAvailable else { return [] }
        let calendar = Calendar.current
        let startOfReferenceDay = calendar.startOfDay(for: referenceDate)
        guard let startDate = calendar.date(byAdding: .day, value: -days, to: startOfReferenceDay) else { return [] }
        let predicate = Self.otherSourcesWorkoutPredicate(from: startDate, to: referenceDate)
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                resolve(Self.workoutSummaries(samples, unlessFailed: error))
            }
        }
    }

    /// Workouts starting in `[start, end]` written by any source but Emuqu.
    nonisolated static func otherSourcesWorkoutPredicate(from start: Date, to end: Date) -> NSPredicate {
        let window = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let notOwnSource = NSCompoundPredicate(notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: HKSource.default()))
        return NSCompoundPredicate(andPredicateWithSubpredicates: [window, notOwnSource])
    }

    /// The query's workouts; no workouts when HealthKit answered that the
    /// app may not read them (`isUnauthorizedAnswer`); nil (logged) for any
    /// other error, which is a query that did not get an answer.
    nonisolated static func workoutSummaries(
        _ samples: [HKSample]?, unlessFailed error: (any Error)?
    ) -> [HealthKitManager.WorkoutSummary]? {
        guard let error else { return workoutSummaries(samples) }
        if isUnauthorizedAnswer(error) {
            debugLog("[TrainingHealthQueries] Workouts are not authorized — reading them as none", level: .info)
            return []
        }
        debugLog("[TrainingHealthQueries] Workout query failed: \(error.localizedDescription)", level: .warning)
        return nil
    }

    /// True for the HealthKit errors that answer the query rather than fail
    /// it: authorization was never asked for (the user skipped the Health
    /// step) or was denied. Asking again gives the same answer until the
    /// user changes it in Settings, so treating these as a failed query
    /// would keep the training load from ever being computed.
    nonisolated static func isUnauthorizedAnswer(_ error: any Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == HKErrorDomain else { return false }
        return nsError.code == HKError.Code.errorAuthorizationNotDetermined.rawValue
            || nsError.code == HKError.Code.errorAuthorizationDenied.rawValue
    }

    nonisolated private static func workoutSummaries(_ samples: [HKSample]?) -> [HealthKitManager.WorkoutSummary] {
        guard let workouts = samples as? [HKWorkout] else { return [] }
        return deduplicateWorkouts(workouts.compactMap(Self.summary(for:)))
    }

    /// Drop ghost workouts: HealthKit (often via Strava sync, Apple
    /// auto-detection, or third-party watch faces) sometimes writes a
    /// zero/near-zero-duration HKWorkout alongside the real one — usually a
    /// different activityType (e.g. a 0-second "Run" next to a real "Walk").
    /// They survive dedup because their intersection with the real workout is
    /// zero seconds, so `overlaps()` returns false and the type-mismatch branch
    /// keeps both. Anything under a minute can't be a real session and produces
    /// TRIMP ≈ 0 anyway, so we filter at the source where every downstream
    /// caller (dashboard, training detail, daily TRIMP buildup) benefits.
    nonisolated private static func summary(for workout: HKWorkout) -> HealthKitManager.WorkoutSummary? {
        let duration = workout.duration / 60.0 // Convert to minutes
        guard duration >= 1.0 else { return nil }
        let hr = heartRateStats(for: workout)
        return HealthKitManager.WorkoutSummary(
            date: workout.startDate,
            type: workout.workoutActivityType,
            durationMinutes: duration,
            caloriesBurned: activeCalories(for: workout),
            averageHR: hr.average,
            maxHR: hr.max
        )
    }

    nonisolated private static func activeCalories(for workout: HKWorkout) -> Double? {
        guard let energyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
              let stats = workout.statistics(for: energyType)
        else { return nil }
        return stats.sumQuantity()?.doubleValue(for: .kilocalorie())
    }

    nonisolated private static func heartRateStats(for workout: HKWorkout) -> (average: Double?, max: Double?) {
        guard let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              let hrStats = workout.statistics(for: hrType)
        else { return (nil, nil) }
        let bpm = HKUnit(from: "count/min")
        return (
            hrStats.averageQuantity()?.doubleValue(for: bpm),
            hrStats.maximumQuantity()?.doubleValue(for: bpm)
        )
    }

    /// Pull the full GPS route of the workout overlapping `[start, end]` from
    /// HealthKit — used to recover a route whose phone-side GPS died mid-
    /// session (e.g. an app crash). Prefers a workout recorded by ANOTHER
    /// source (the Apple Watch) over our own written copy, since ours only
    /// holds the truncated phone track. Returns nil when there's no matching
    /// workout, no route series, no locations, or no answer from Apple Health
    /// (so the caller can fall back).
    func fetchWorkoutRoute(from start: Date, to end: Date) async -> SegmentedTrack? {
        guard access.isAvailable, end > start else { return nil }
        guard let workout = await bestOverlappingWorkout(from: start, to: end),
              let route = await answeredRoute(for: workout) else { return nil }
        return route.fixes.isEmpty ? nil : route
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
        if let error, !isUnauthorizedAnswer(error) {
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
    /// not overlap the session and is never taken.
    private func bestOverlappingWorkout(from start: Date, to end: Date) async -> HKWorkout? {
        let pad: TimeInterval = 15 * 60
        let predicate = HKQuery.predicateForSamples(
            withStart: start.addingTimeInterval(-pad),
            end: end.addingTimeInterval(pad),
            options: []
        )
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, _ in
                resolve(Self.preferredWorkout((samples as? [HKWorkout]) ?? [], start: start, end: end))
            }
        }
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
                return resolve(isUnauthorizedAnswer(error) ? [] : nil)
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
    func fetchPassiveDistanceMeters(from start: Date, to end: Date) async -> Double {
        guard access.isAvailable, end > start,
              let distType = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning)
        else { return 0 }

        let timePredicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let notOwnSource = NSCompoundPredicate(
            notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: HKSource.default())
        )
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [timePredicate, notOwnSource])

        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKStatisticsQuery(
                quantityType: distType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, statistics, _ in
                resolve(statistics?.sumQuantity()?.doubleValue(for: .meter()) ?? 0)
            }
        } ?? 0
    }

    /// Check whether any HealthKit workout exists in a specific time range.
    /// Used to detect if the user exercised between two sleep sessions —
    /// if so, the second sleep shouldn't be merged into the first.
    func hasWorkoutInRange(from start: Date, to end: Date) async -> Bool {
        guard access.isAvailable, end > start else { return false }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, _ in
                resolve(Self.foundWorkout(samples, from: start, to: end))
            }
        } ?? false
    }

    nonisolated private static func foundWorkout(_ samples: [HKSample]?, from start: Date, to end: Date) -> Bool {
        let found = (samples?.count ?? 0) > 0
        if found {
            debugLog("[HealthKitManager] Found workout between \(start) and \(end) — skipping sleep merge")
        }
        return found
    }

    /// Fetch workouts for extended period (needed for CTL calculation)
    func fetchWorkoutsExtended(days: Int = 60, relativeTo referenceDate: Date = Date()) async -> [HealthKitManager.WorkoutSummary] {
        await fetchWorkouts(days: days, relativeTo: referenceDate)
    }

    /// `fetchWorkoutsExtended`, but nil when HealthKit did not answer (the
    /// query failed or timed out) rather than an empty list, so a caller
    /// that publishes and persists the result does not take a failed query
    /// for a period with no workouts.
    func fetchWorkoutsExtendedIfAnswered(days: Int, relativeTo referenceDate: Date) async -> [HealthKitManager.WorkoutSummary]? {
        await queryWorkouts(days: days, relativeTo: referenceDate)
    }

    /// Fetch Apple's computed resting heart rate from HealthKit, as it stood
    /// at `referenceDate`.
    /// This is a daily metric derived by Apple Watch from all-day HR monitoring,
    /// more stable than instantaneous minimum HR for TRIMP calculations.
    /// Only a sample from the `WorkoutLoadRestingHR.maxAgeDays` before
    /// `referenceDate` counts:
    /// a value from a Watch the user stopped wearing months ago must not
    /// anchor every HR-only TRIMP, so with none that recent this returns nil
    /// and the anchors fall back to the resting-HR setting.
    /// The app's own resting-HR exports are left out
    /// (`hrReadExcludingOwnWrites`): reading the nocturnal median Emuqu wrote
    /// back as Apple's value would anchor training load to the app's own
    /// output.
    /// Internal (not private) so `TrainingMetricsCache.buildDailySeries` resolves
    /// resting HR the SAME way as `calculateTrainingMetrics` — see the note
    /// there. Both must use one source or their HR-backed TRIMP diverges.
    func fetchAppleRestingHR(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable else { return nil }
        guard let rhrType = HKQuantityType.quantityType(forIdentifier: .restingHeartRate) else {
            debugLog("[HealthKitManager] Resting heart rate type unavailable")
            return nil
        }
        let since = Calendar.current.date(byAdding: .day, value: -WorkoutLoadRestingHR.maxAgeDays, to: referenceDate)
        let latest = await latestQuantitySample(
            rhrType, unit: HKUnit.count().unitDivided(by: .minute()), since: since, until: referenceDate
        )
        if let latest { WorkoutLoadRestingHR.record(latest.value, measuredAt: latest.date) }
        return latest?.value
    }

    /// Fetch the latest VO2max from HealthKit as of `referenceDate`.
    func fetchVO2Max(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable, let vo2Type = HKTypes.quantity(.vo2Max) else { return nil }
        let vo2 = await latestQuantitySample(vo2Type, unit: HKUnit(from: "ml/kg*min"), since: nil, until: referenceDate)?.value
        if vo2 == nil { debugLog("[HealthKitManager] No VO2max data found") }
        return vo2
    }

    /// Most recent sample of a quantity type that ended by `until`, in the
    /// requested unit, with its end date; with `since`, only samples starting
    /// at or after it. Samples this app wrote are never read back.
    private func latestQuantitySample(_ type: HKQuantityType, unit: HKUnit, since: Date?, until: Date) async -> (value: Double, date: Date)? {
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let window = HKQuery.predicateForSamples(withStart: since, end: until, options: [.strictStartDate, .strictEndDate])
        let predicate = heartRate.hrReadExcludingOwnWrites(dateRange: window)
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, _ in
                resolve(Self.newestValueAndDate(samples, unit: unit))
            }
        }
    }

    /// The first (newest) sample's value in `unit` and its end date.
    nonisolated private static func newestValueAndDate(_ samples: [HKSample]?, unit: HKUnit) -> (value: Double, date: Date)? {
        guard let sample = samples?.first as? HKQuantitySample else { return nil }
        return (sample.quantity.doubleValue(for: unit), sample.endDate)
    }

    /// Calculate TrainingPeaks-style ATL/CTL/TSB using exponentially weighted moving averages
    /// - ATL: 7-day time constant (acute training load / "fatigue")
    /// - CTL: 42-day time constant (chronic training load / "fitness")
    /// - TSB: CTL - ATL ("form" or freshness)
    /// - restingHR / userMaxHR: the anchors HR-only workouts are scored
    ///   against. Nil resolves them the one way every training-load path does
    ///   (`trainingHeartRateAnchors`: Apple's resting HR, else the user's
    ///   setting; the user's max HR).
    /// - forMorningReading: If true, calculates through YESTERDAY (morning readings reflect overnight recovery)
    func calculateTrainingMetrics(
        restingHR: Double? = nil,
        userMaxHR: Double? = nil,
        forMorningReading: Bool = true,
        relativeTo referenceDate: Date = Date(),
        additionalWorkouts: [HealthKitManager.WorkoutSummary] = [],
        preloadedHealthKitWorkouts: [HealthKitManager.WorkoutSummary]? = nil
    ) async -> HealthKitManager.TrainingMetrics {
        let anchors = await heartRateAnchors(restingHR: restingHR, maxHR: userMaxHR, relativeTo: referenceDate)
        let allWorkouts = await mergedTrainingWorkouts(
            referenceDate: referenceDate,
            additionalWorkouts: additionalWorkouts,
            preloadedHealthKitWorkouts: preloadedHealthKitWorkouts
        )
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: referenceDate)
        let dailyTrimp = Self.buildDailyTrimp(
            workouts: allWorkouts, anchors: anchors, today: today,
            forMorningReading: forMorningReading, calendar: calendar
        )
        var metrics = Self.metrics(
            dailyTrimp: dailyTrimp, allWorkouts: allWorkouts, today: today,
            calendar: calendar, forMorningReading: forMorningReading
        )
        await applyVO2Max(to: &metrics, relativeTo: referenceDate)
        return metrics
    }

    /// The heart-rate anchors training load scores HR-only workouts against:
    /// Apple's measured resting HR as of `referenceDate` when Health has one,
    /// else the user's resting-HR setting, and the user's max HR. The live
    /// metrics and the cache's day-by-day series both resolve them here.
    func trainingHeartRateAnchors(relativeTo referenceDate: Date = Date()) async -> TrainingLoadSeries.HeartRateAnchors {
        let apple = await fetchAppleRestingHR(relativeTo: referenceDate)
        let settings = access.settingsProvider()
        return .resolve(
            appleRestingHR: apple, settingRestingHR: settings.effectiveRestingHR, settingMaxHR: settings.effectiveMaxHR,
            settingLTHR: settings.effectiveLTHR, settingSex: settings.biologicalSex
        )
    }

    /// The caller's anchors, with any it left nil resolved by
    /// `trainingHeartRateAnchors`. LTHR and sex are always the user's
    /// (`effectiveLTHR`, the one the strap's hrTSS divides by).
    private func heartRateAnchors(restingHR: Double?, maxHR: Double?, relativeTo referenceDate: Date) async -> TrainingLoadSeries.HeartRateAnchors {
        let settings = access.settingsProvider()
        let lthr = Double(settings.effectiveLTHR)
        let sex = WorkoutAnalyzer.BanisterSex(settings.biologicalSex)
        if let restingHR, let maxHR { return .init(restingHR: restingHR, maxHR: maxHR, lthr: lthr, sex: sex) }
        let resolved = await trainingHeartRateAnchors(relativeTo: referenceDate)
        return .init(restingHR: restingHR ?? resolved.restingHR, maxHR: maxHR ?? resolved.maxHR, lthr: lthr, sex: sex)
    }

    /// Morning readings stop at yesterday, so today's load is not applied;
    /// the live view takes today as one more EWMA step.
    nonisolated private static func metrics(
        dailyTrimp: [Date: Double],
        allWorkouts: [HealthKitManager.WorkoutSummary],
        today: Date,
        calendar: Calendar,
        forMorningReading: Bool
    ) -> HealthKitManager.TrainingMetrics {
        let todayTrimp = dailyTrimp[today] ?? 0
        let lastDay = forMorningReading ? (calendar.date(byAdding: .day, value: -1, to: today) ?? today) : today
        let load = TrainingLoadSeries.point(through: lastDay, in: dailyTrimp)
        return HealthKitManager.TrainingMetrics(
            atl: load.atl, ctl: load.ctl, tsb: load.tsb,
            dailyTrimp: dailyTrimp, todayTrimp: todayTrimp,
            todayWorkouts: allWorkouts.filter { calendar.isDate($0.date, inSameDayAs: today) },
            recentWorkouts: recentWorkouts(allWorkouts, today: today, calendar: calendar)
        )
    }

    /// The workouts the live metrics are built from: the last
    /// `ewmaLookbackDays` of HealthKit workouts (or the caller's preloaded
    /// list, which may reach further back; `buildDailyTrimp` drops anything
    /// older than its window) merged with the app's own archive.
    ///
    /// `additionalWorkouts` lets the caller fold in explicit extras. The
    /// archive merge happens here rather than in `TrainingMetricsCache` so
    /// every caller gets it: the repair path
    /// (`calculateTrainingLoad → calculateTrainingMetrics`), session
    /// acceptance and reanalysis would otherwise see HealthKit only and
    /// freeze ATL=CTL=0 into the snapshot when HealthKit is empty.
    ///
    /// `fromAppArchive` does not require the main actor (see its
    /// doc-comment) and runs in a detached task: this type is main-actor
    /// isolated, and the 100+ lightweight decodes on main produce a 20 s
    /// tap-to-Start hang.
    ///
    /// Archive (H10) is authoritative; HealthKit only fills in training the app
    /// didn't record — see `mergeArchiveAuthoritative`.
    private func mergedTrainingWorkouts(
        referenceDate: Date,
        additionalWorkouts: [HealthKitManager.WorkoutSummary],
        preloadedHealthKitWorkouts: [HealthKitManager.WorkoutSummary]?
    ) async -> [HealthKitManager.WorkoutSummary] {
        let healthKitWorkouts: [HealthKitManager.WorkoutSummary]
        if let preloaded = preloadedHealthKitWorkouts {
            healthKitWorkouts = preloaded
        } else {
            healthKitWorkouts = await fetchWorkoutsExtended(days: Self.ewmaLookbackDays, relativeTo: referenceDate)
        }
        let archive = self.archive()
        let ftp = TrainingLoadPrecedence.FTPAnchors.current(access.settingsProvider())
        let archiveWorkouts = await Task.detached(priority: .userInitiated) {
            HealthKitManager.WorkoutSummary.fromAppArchive(archive: archive, days: Self.ewmaLookbackDays, relativeTo: referenceDate, ftp: ftp)
        }.value
        return Self.mergeArchiveAuthoritative(
            archive: archiveWorkouts,
            healthKit: healthKitWorkouts,
            additional: additionalWorkouts
        )
    }

    /// The last `days` calendar days of training, today included: every
    /// archive workout plus the HealthKit ones that don't overlap it
    /// (`mergeArchiveAuthoritative`). `healthKitWorkouts` are the caller's
    /// fetch of the same days (`fetchRecentWorkouts`). Both reach back to the
    /// start of the day `days` days ago, one day more than that, so the merge
    /// is trimmed to the window the weekly load score is normalised over.
    private func recentMergedWorkouts(
        days: Int, relativeTo referenceDate: Date, healthKitWorkouts: [HealthKitManager.WorkoutSummary]
    ) async -> [HealthKitManager.WorkoutSummary] {
        let archive = self.archive()
        let ftp = TrainingLoadPrecedence.FTPAnchors.current(access.settingsProvider())
        let archiveWorkouts = await Task.detached(priority: .userInitiated) {
            HealthKitManager.WorkoutSummary.fromAppArchive(archive: archive, days: days, relativeTo: referenceDate, ftp: ftp)
        }.value
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: referenceDate)
        let firstDay = calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
        return Self.mergeArchiveAuthoritative(archive: archiveWorkouts, healthKit: healthKitWorkouts).filter { $0.date >= firstDay }
    }

    /// `Calendar.date` returns optional; falls back to `today` so
    /// the recent-workouts filter degrades to "none" rather than crashing on
    /// the rare invalid-component case.
    nonisolated private static func recentWorkouts(_ all: [HealthKitManager.WorkoutSummary], today: Date, calendar: Calendar) -> [HealthKitManager.WorkoutSummary] {
        let fourteenDaysAgo = calendar.date(byAdding: .day, value: -14, to: today) ?? today
        return all.filter { $0.date >= fourteenDaysAgo }.sorted { $0.date > $1.date }
    }

    /// Fold the latest VO2max + 30-day trend into the metrics
    /// snapshot so the sync `TrainingMetricsCache.snapshot()` path makes them
    /// visible to the AI tool layer without an async hop. Both stay nil when no
    /// HealthKit data exists. Read as of `referenceDate`, so a reanalysis of a
    /// past day stores that day's VO2max, not today's.
    private func applyVO2Max(to metrics: inout HealthKitManager.TrainingMetrics, relativeTo referenceDate: Date) async {
        metrics.vo2MaxLatest = await fetchVO2Max(relativeTo: referenceDate)
        guard let trend = await fetchVO2MaxTrend(days: 30, relativeTo: referenceDate) else { return }
        metrics.vo2MaxChange30Days = trend.latest - trend.oldestInWindow
        metrics.vo2MaxSampleCount30Days = trend.sampleCount
    }

    /// Daily load over the EWMA lookback window, through today
    /// (`TrainingLoadSeries.dailyLoad`, the builder the cache's series uses
    /// too). The window's oldest day is `ewmaLookbackDays` before the last
    /// EWMA day (yesterday for a morning reading, else today). Today is
    /// always bucketed, so a morning reading still reports today's load
    /// without stepping the EWMA with it.
    nonisolated private static func buildDailyTrimp(
        workouts: [HealthKitManager.WorkoutSummary], anchors: TrainingLoadSeries.HeartRateAnchors,
        today: Date, forMorningReading: Bool, calendar: Calendar
    ) -> [Date: Double] {
        let ewmaEndDate = forMorningReading
            ? (calendar.date(byAdding: .day, value: -1, to: today) ?? today)
            : today
        let earliestBucket = calendar.date(byAdding: .day, value: -(ewmaLookbackDays - 1), to: ewmaEndDate) ?? ewmaEndDate
        let daily = TrainingLoadSeries.dailyLoad(
            workouts: workouts, firstDay: earliestBucket, lastDay: today, anchors: anchors, calendar: calendar
        )
        logLoadSources(workouts, from: earliestBucket, through: today, calendar: calendar)
        return daily
    }

    /// One line per build saying how many workouts were scored by power and
    /// how many by heart rate, so a log shows which path the load took.
    nonisolated private static func logLoadSources(
        _ workouts: [HealthKitManager.WorkoutSummary], from first: Date, through last: Date, calendar: Calendar
    ) {
        let inWindow = workouts.filter { (first ... last).contains(calendar.startOfDay(for: $0.date)) }
        guard !inWindow.isEmpty else { return }
        let powerBacked = inWindow.filter { $0.precomputedLoadSource == "power" }.count
        debugLog("[HealthKitManager.TrainingLoad] dailyTRIMP built from \(inWindow.count) workouts — \(powerBacked) power-backed, \(inWindow.count - powerBacked) other")
    }

    /// Lookback window for the live EWMA chain. 180 days ≈ 4.3× the 42-day
    /// CTL time constant, so the zero seed leaves e^(−180/42) ≈ 1.4 % of
    /// the CTL of 180 days ago in today's CTL — no "seed from average"
    /// (that biased CTL toward the older, lower-volume tail).
    nonisolated static let ewmaLookbackDays = 180

    /// Calculate comprehensive training load
    /// - forMorningReading: If true, calculates through yesterday (for stored morning HRV context)
    ///                      If false, includes today's training (for live current-state display)
    ///
    /// The recent workouts, weekly load and days since a hard workout come
    /// from the same archive-authoritative merge as the ATL/CTL metrics, so a
    /// strap workout that never reached HealthKit counts in all of them, and
    /// all of them use the same resolved heart-rate anchors.
    ///
    /// VO2max and its 30-day trend come from the metrics, which
    /// `calculateTrainingMetrics` (`applyVO2Max`) has already read once.
    func calculateTrainingLoad(days: Int = 7, forMorningReading: Bool = true, relativeTo referenceDate: Date = Date()) async -> HealthKitManager.TrainingLoad {
        let recent = await fetchRecentWorkouts(days: days, relativeTo: referenceDate)
        return await trainingLoad(
            days: days, forMorningReading: forMorningReading, relativeTo: referenceDate,
            recentHealthKit: recent, extendedHealthKit: nil
        )
    }

    /// `calculateTrainingLoad`, but nil when HealthKit did not answer either
    /// workout query (`queryWorkouts`: the store locked, an error, a
    /// timeout). A caller that rewrites a stored snapshot from the result
    /// must not take a query that failed for a period with no workouts: the
    /// load would read low, from the archive's workouts alone.
    func answeredTrainingLoad(
        days: Int = 7, forMorningReading: Bool = true, relativeTo referenceDate: Date
    ) async -> HealthKitManager.TrainingLoad? {
        guard let recent = await queryWorkouts(days: days, relativeTo: referenceDate),
              let extended = await queryWorkouts(days: Self.ewmaLookbackDays, relativeTo: referenceDate) else {
            debugLog("[TrainingHealthQueries] Health did not answer the workout query for \(referenceDate); no load built", level: .warning)
            return nil
        }
        return await trainingLoad(
            days: days, forMorningReading: forMorningReading, relativeTo: referenceDate,
            recentHealthKit: recent, extendedHealthKit: extended
        )
    }

    /// The load built from HealthKit workouts already fetched: `recentHealthKit`
    /// for the last `days` days, and `extendedHealthKit` for the EWMA chain
    /// (nil fetches it, reading a failed query as none).
    private func trainingLoad(
        days: Int, forMorningReading: Bool, relativeTo referenceDate: Date,
        recentHealthKit: [HealthKitManager.WorkoutSummary], extendedHealthKit: [HealthKitManager.WorkoutSummary]?
    ) async -> HealthKitManager.TrainingLoad {
        let workouts = await recentMergedWorkouts(days: days, relativeTo: referenceDate, healthKitWorkouts: recentHealthKit)
        let anchors = await trainingHeartRateAnchors()
        let metrics = await calculateTrainingMetrics(
            restingHR: anchors.restingHR, userMaxHR: anchors.maxHR,
            forMorningReading: forMorningReading, relativeTo: referenceDate,
            preloadedHealthKitWorkouts: extendedHealthKit
        )
        var load = Self.trainingLoad(
            workouts: workouts, days: days, anchors: anchors, vo2Max: metrics.vo2MaxLatest,
            metrics: metrics, relativeTo: referenceDate
        )
        load.vo2MaxChange30Days = metrics.vo2MaxChange30Days
        load.vo2MaxSampleCount30Days = metrics.vo2MaxSampleCount30Days
        return load
    }

    /// The training load from already-fetched parts. Weekly load score: the
    /// sum of intensity scores, normalised to 7 days, capped at 100. Intensity
    /// and "hard" are both judged against `anchors`.
    static func trainingLoad(
        workouts: [HealthKitManager.WorkoutSummary],
        days: Int,
        anchors: TrainingLoadSeries.HeartRateAnchors,
        vo2Max: Double?,
        metrics: HealthKitManager.TrainingMetrics,
        relativeTo referenceDate: Date
    ) -> HealthKitManager.TrainingLoad {
        let intensity = workouts.reduce(0) { $0 + $1.intensityScore(anchors: anchors) }
        return HealthKitManager.TrainingLoad(
            vo2Max: vo2Max,
            recentWorkouts: workouts,
            weeklyLoadScore: min(intensity / Double(max(days, 1)) * 7, 100),
            daysSinceHardWorkout: HealthKitManager.TrainingLoad.daysSinceHardWorkout(
                in: workouts, anchors: anchors, relativeTo: referenceDate
            ),
            acuteChronicRatio: metrics.acuteChronicRatio,
            metrics: metrics
        )
    }
}
