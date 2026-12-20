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
    /// oldestInWindow. nil tuple when the user has zero samples or the app
    /// may not read VO2max. A past `referenceDate` (a reanalysis) reads the
    /// trend as it stood then. Throws when the query failed or timed out,
    /// which is not the same as no samples.
    func answeredVO2MaxTrend(days: Int = 30, relativeTo referenceDate: Date = Date()) async throws -> VO2Trend? {
        guard access.isAvailable, let vo2Type = HKTypes.quantity(.vo2Max) else { return nil }
        let windowStart = Calendar.current.date(byAdding: .day, value: -days, to: referenceDate) ?? referenceDate
        let predicate = HKQuery.predicateForSamples(withStart: windowStart, end: referenceDate, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: true)
        return try await access.runBoundedThrowingQuery(
            timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec,
            makeQuery: { resolve in
                HKSampleQuery(sampleType: vo2Type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, samples, error in
                    resolve(Self.vo2Trend(from: samples, unlessFailed: error))
                }
            },
            onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut("VO2max trend")) }
        )
    }

    /// The newest VO2max, the oldest in the window and how many there are.
    typealias VO2Trend = (latest: Double, oldestInWindow: Double, sampleCount: Int)

    /// The trend, none when the app may not read VO2max, or the error for
    /// any other failure.
    nonisolated static func vo2Trend(from samples: [HKSample]?, unlessFailed error: (any Error)?) -> Result<VO2Trend?, any Error> {
        if let error, !answersAsNone(error) { return .failure(error) }
        let vo2Unit = HKUnit(from: "ml/kg*min")
        let values = (samples ?? []).compactMap { ($0 as? HKQuantitySample)?.quantity.doubleValue(for: vo2Unit) }
        guard let latest = values.last, let oldest = values.first else { return .success(nil) }
        return .success((latest, oldest, values.count))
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
    func queryWorkouts(days: Int, relativeTo referenceDate: Date) async -> [HealthKitManager.WorkoutSummary]? {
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

    /// The query's workouts; no workouts for an error that answers with none
    /// (`answersAsNone`); nil (logged) for any other error, which is a query
    /// that did not get an answer.
    nonisolated static func workoutSummaries(
        _ samples: [HKSample]?, unlessFailed error: (any Error)?
    ) -> [HealthKitManager.WorkoutSummary]? {
        guard let error else { return workoutSummaries(samples) }
        if answersAsNone(error) {
            debugLog("[TrainingHealthQueries] Workouts answered as none (\(error.localizedDescription)) — reading them as none", level: .info)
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

    /// True for an error that answers a read with "none": an authorization
    /// refusal (`isUnauthorizedAnswer`), HealthKit reporting no data, or
    /// Apple Health not being on this device. Any other error, a timeout
    /// included, leaves the read unanswered, to be read again rather than
    /// kept as nothing there.
    nonisolated static func answersAsNone(_ error: any Error) -> Bool {
        if isUnauthorizedAnswer(error) { return true }
        if case .notAvailable? = error as? HealthStoreError { return true }
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain && nsError.code == HKError.Code.errorNoData.rawValue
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
        await Self.noneIfUnanswered("Apple resting heart rate") { try await answeredAppleRestingHR(relativeTo: referenceDate) }
    }

    /// `fetchAppleRestingHR`, but throwing when the query failed or timed
    /// out, which is not the same as no recent value.
    func answeredAppleRestingHR(relativeTo referenceDate: Date) async throws -> Double? {
        guard access.isAvailable else { return nil }
        guard let rhrType = HKQuantityType.quantityType(forIdentifier: .restingHeartRate) else {
            debugLog("[HealthKitManager] Resting heart rate type unavailable")
            return nil
        }
        let since = Calendar.current.date(byAdding: .day, value: -WorkoutLoadRestingHR.maxAgeDays, to: referenceDate)
        let latest = try await latestQuantitySample(
            rhrType, unit: HKUnit.count().unitDivided(by: .minute()), since: since, until: referenceDate
        )
        if let latest { WorkoutLoadRestingHR.record(latest.value, measuredAt: latest.date) }
        return latest?.value
    }

    /// The latest VO2max from HealthKit as of `referenceDate`; nil when there
    /// is none. Throws when the query failed or timed out.
    func answeredVO2Max(relativeTo referenceDate: Date) async throws -> Double? {
        guard access.isAvailable, let vo2Type = HKTypes.quantity(.vo2Max) else { return nil }
        let vo2 = try await latestQuantitySample(vo2Type, unit: HKUnit(from: "ml/kg*min"), since: nil, until: referenceDate)?.value
        if vo2 == nil { debugLog("[HealthKitManager] No VO2max data found") }
        return vo2
    }

    /// The read's value, or none (logged) when Apple Health did not answer:
    /// for a reader that shows what it read rather than keeping it.
    static func noneIfUnanswered<Value>(_ what: String, _ read: () async throws -> Value?) async -> Value? {
        do {
            return try await read()
        } catch {
            debugLog("[TrainingHealthQueries] \(what) read unanswered: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    /// Most recent sample of a quantity type that ended by `until`, in the
    /// requested unit, with its end date; with `since`, only samples starting
    /// at or after it. Samples this app wrote are never read back. Throws when
    /// the query failed or timed out.
    private func latestQuantitySample(_ type: HKQuantityType, unit: HKUnit, since: Date?, until: Date) async throws -> DatedQuantity? {
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let window = HKQuery.predicateForSamples(withStart: since, end: until, options: [.strictStartDate, .strictEndDate])
        let predicate = heartRate.hrReadExcludingOwnWrites(dateRange: window)
        let label = "latest \(type.identifier)"
        return try await access.runBoundedThrowingQuery(
            timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec,
            makeQuery: { resolve in
                HKSampleQuery(sampleType: type, predicate: predicate, limit: 1, sortDescriptors: [sortDescriptor]) { _, samples, error in
                    resolve(Self.newestValueAndDate(samples, unit: unit, unlessFailed: error))
                }
            },
            onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut(label)) }
        )
    }

    /// A quantity's value and the date its sample ended.
    typealias DatedQuantity = (value: Double, date: Date)

    /// The first (newest) sample's value in `unit` and its end date; none
    /// when there is no sample or the app may not read the type; the error
    /// for any other failure.
    nonisolated static func newestValueAndDate(
        _ samples: [HKSample]?, unit: HKUnit, unlessFailed error: (any Error)?
    ) -> Result<DatedQuantity?, any Error> {
        if let error, !answersAsNone(error) { return .failure(error) }
        guard let sample = samples?.first as? HKQuantitySample else { return .success(nil) }
        return .success((sample.quantity.doubleValue(for: unit), sample.endDate))
    }
}
