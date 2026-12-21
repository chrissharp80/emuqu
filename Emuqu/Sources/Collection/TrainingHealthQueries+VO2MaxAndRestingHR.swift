// Apple Health's latest VO2 max and its trend, and Apple's resting heart rate.

import CoreLocation
import Foundation
import HealthKit
import os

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
    /// Throws when the query failed or timed out, which is not the same as no
    /// recent value. Internal (not private) so `TrainingMetricsCache.buildDailySeries`
    /// resolves resting HR the SAME way as `calculateTrainingMetrics` — see the
    /// note there. Both must use one source or their HR-backed TRIMP diverges.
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
