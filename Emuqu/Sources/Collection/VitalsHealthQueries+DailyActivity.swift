// Daily step, distance and flight totals aggregated by Apple Health across
// all sources.

import Foundation
import HealthKit

extension VitalsHealthQueries {
    // HealthKit-aggregated step / distance / flight totals across ALL
    // sources — iPhone CMPedometer, Apple Watch, third-party trackers.
    // The user wants TOTAL daily activity, not just iPhone-only
    // CMPedometer. The Fitness pill needs a workout-vs-passive split
    // built from these aggregates: workout steps come from
    // `activityAnswer(from: workoutStart, to: workoutEnd)`; passive
    // steps = total - workout.

    /// Last `days` days of HealthKit-aggregated activity, most-recent first
    /// (`days` includes today, so 7 is today and the 6 before it), each day
    /// answered or not: a day any of whose three sums failed or
    /// timed out is `.unanswered`, never a day of zeros.
    func fetchDailyActivityAnswer(days: Int = 7) async -> [HealthKitManager.DayActivityAnswer] {
        guard access.isAvailable else { return [] }
        var out: [HealthKitManager.DayActivityAnswer] = []
        for (dayStart, dayEnd) in Self.activityDays(days, now: Date()) {
            await out.append(activityAnswer(from: dayStart, to: dayEnd))
        }
        return out
    }

    /// The day windows `fetchDailyActivityAnswer` reads: today first, each from
    /// its start to the next day's start or `now`.
    nonisolated static func activityDays(_ days: Int, now: Date) -> [(start: Date, end: Date)] {
        let cal = Calendar.current
        return (0 ..< max(1, days)).compactMap { offset in
            guard let dayStart = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: now)) else { return nil }
            let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? now
            return (dayStart, min(dayEnd, now))
        }
    }

    /// Steps, distance and flights summed across all sources over `[start, end]`,
    /// answered or not: a window any of whose three sums failed or timed out is
    /// `.unanswered(start)`, never zeros.
    func activityAnswer(from start: Date, to end: Date) async -> HealthKitManager.DayActivityAnswer {
        guard access.isAvailable, end > start,
              let stepType = HKQuantityType.quantityType(forIdentifier: .stepCount),
              let distType = HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning),
              let flightsType = HKQuantityType.quantityType(forIdentifier: .flightsClimbed) else {
            return .answered(HealthKitManager.DailyActivity(date: start, stepCount: 0, distanceMeters: 0, flightsClimbed: 0))
        }
        async let steps = sumActivityQuantity(type: stepType, unit: .count(), from: start, to: end)
        async let distance = sumActivityQuantity(type: distType, unit: .meter(), from: start, to: end)
        async let flights = sumActivityQuantity(type: flightsType, unit: .count(), from: start, to: end)
        guard let stepSum = await steps, let distanceSum = await distance, let flightSum = await flights else { return .unanswered(start) }
        return .answered(HealthKitManager.DailyActivity(date: start, stepCount: Int(stepSum), distanceMeters: distanceSum, flightsClimbed: Int(flightSum)))
    }

    /// Generic cumulative-sum statistics query for activity quantities: the
    /// sum, 0 when HealthKit has no samples in the range, nil when the query
    /// failed (HealthKit locked or not authorized, or the timeout), logged.
    private func sumActivityQuantity(
        type: HKQuantityType,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let typeName = type.identifier
        let sum: Double? = await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, statistics, error in
                resolve(Self.activitySum(statistics, error: error, unit: unit, typeName: typeName))
            }
        }
        if sum == nil { debugLog("[HealthKitManager] \(typeName) total unavailable (query failed or timed out)") }
        return sum
    }

    /// An error that answers the read with none
    /// (`TrainingHealthQueries.answersAsNone`: no samples, access refused or
    /// never asked, Health not on the device) and no sum are a real 0; any
    /// other error is nil.
    nonisolated static func activitySum(_ statistics: HKStatistics?, error: Error?, unit: HKUnit, typeName: String) -> Double? {
        if let error {
            guard TrainingHealthQueries.answersAsNone(error) else {
                debugLog("[HealthKitManager] \(typeName) sum query error: \(error.localizedDescription)", level: .warning)
                return nil
            }
            return 0
        }
        return statistics?.sumQuantity()?.doubleValue(for: unit) ?? 0
    }
}
