import CoreLocation
import Foundation
import HealthKit
import os

/// HealthKit queries about training: workouts, routes, VO2 max, training load.
///
/// A value over the parts it uses: queries run through `access`, and
/// heart-rate reads use `heartRate`'s predicate, and the app's own workouts
/// are read from `archive`.
@MainActor
struct TrainingHealthQueries {
    let access: HealthKitAccess
    let heartRate: HeartRateHealthQueries
    /// The archive whose workouts training load merges with HealthKit's,
    /// resolved on each read.
    let archive: @Sendable () -> SessionArchive
}

extension TrainingHealthQueries {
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
}
