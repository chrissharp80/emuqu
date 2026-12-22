// Resting heart rate for recovery vitals: Apple Watch's own resting sample,
// falling back to the minimum heart rate over the same 36-hour window.

import Foundation
import HealthKit

extension VitalsHealthQueries {
    /// Fetch resting heart rate around a reference date.
    ///
    /// Reads HealthKit's purpose-built `.restingHeartRate` sample first — this is
    /// what Apple Watch writes once a day after computing the user's actual RHR.
    /// Falls back to the minimum `.heartRate` sample over the same 36h window
    /// only when no RHR sample exists (older devices, users without an Apple
    /// Watch): the lowest instantaneous reading, a stand-in that reads at or
    /// below a true resting HR, used because nothing better exists then.
    ///
    /// Excludes our own RHR/HR writes. The app
    /// exports a daily `.restingHeartRate` sample and minute-level `.heartRate`
    /// samples; without that filter the "primary" RHR read could return the RHR
    /// WE wrote last night instead of the Watch's authoritative value, and the
    /// min-HR fallback could pick up our own exported HR series — both circular
    /// contamination.
    ///
    /// A `.restingHeartRate` read that failed or timed out gets no stand-in:
    /// the field stays empty, and the vitals backfill reads it again, rather
    /// than the minimum being kept as Apple's value.
    func fetchRestingHeartRate(relativeTo referenceDate: Date = Date()) async -> Double? {
        guard access.isAvailable else { return nil }
        let calendar = Calendar.current
        let windowEnd = min(referenceDate, Date())
        let windowStart = calendar.date(byAdding: .hour, value: -36, to: windowEnd) ?? windowEnd  // no force-unwrap
        let datePredicate = HKQuery.predicateForSamples(withStart: windowStart, end: windowEnd, options: .strictStartDate)
        let predicate = heartRate.hrReadExcludingOwnWrites(dateRange: datePredicate)
        switch Self.restingHeartRateStep(after: await watchRestingHeartRateRead(predicate: predicate)) {
        case let .use(bpm): return bpm
        case .unanswered: return nil
        case .readMinimum:
            debugLog("[HealthKitManager] No .restingHeartRate sample found — falling back to the 36h heart-rate minimum")
            return await minimumHeartRate(predicate: predicate)
        }
    }

    /// What follows Apple Watch's resting heart rate read.
    enum RestingHeartRateStep: Equatable {
        case use(Double)
        /// Answered with none: the 36 h heart-rate minimum stands in.
        case readMinimum
        /// Not answered: nothing stands in.
        case unanswered
    }

    nonisolated static func restingHeartRateStep(after read: Result<Double?, any Error>) -> RestingHeartRateStep {
        switch read {
        case let .success(bpm?): return .use(bpm)
        case .success(nil): return .readMinimum
        case let .failure(error):
            debugLog("[HealthKitManager] Resting HR (.restingHeartRate) read unanswered: \(error.localizedDescription) — no stand-in", level: .warning)
            return .unanswered
        }
    }

    /// Apple Watch's daily RHR sample. Searches a 36-hour window so a
    /// late-syncing Watch (writes RHR after morning sync, sometimes hours later
    /// than the sleep session ended) is still picked up. None when there is no
    /// sample or the app may not read it; the error when the read failed or
    /// timed out.
    private func watchRestingHeartRateRead(predicate: NSPredicate) async -> Result<Double?, any Error> {
        guard let rhrType = HKQuantityType.quantityType(forIdentifier: .restingHeartRate) else { return .success(nil) }
        do {
            return .success(try await access.runBoundedThrowingQuery(
                timeout: HealthKitAccess.vitalsQueryTimeoutSec,
                makeQuery: { Self.newestRestingHeartRateQuery(rhrType, predicate: predicate, resolve: $0) },
                onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut("resting heart rate")) }
            ))
        } catch {
            return .failure(error)
        }
    }

    /// The newest `.restingHeartRate` sample in bpm, answered through `resolve`.
    nonisolated private static func newestRestingHeartRateQuery(
        _ type: HKQuantityType, predicate: NSPredicate, resolve: @escaping @Sendable (Result<Double?, any Error>) -> Void
    ) -> HKQuery {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return HKSampleQuery(sampleType: type, predicate: predicate, limit: 1, sortDescriptors: [sortDescriptor]) { _, samples, error in
            resolve(TrainingHealthQueries.newestValueAndDate(samples, unit: bpm, unlessFailed: error).map { $0?.value })
        }
    }

    /// Minimum heart rate over the caller's window (36 h in
    /// `fetchRestingHeartRate`). Only used when no `.restingHeartRate` sample
    /// exists at all.
    private func minimumHeartRate(predicate: NSPredicate) async -> Double? {
        guard let hrType = HKTypes.quantity(.heartRate) else { return nil }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        return await access.runBoundedQuery(timeout: HealthKitAccess.vitalsQueryTimeoutSec) { resolve in
            HKStatisticsQuery(
                quantityType: hrType,
                quantitySamplePredicate: predicate,
                options: .discreteMin
            ) { _, statistics, error in
                resolve(Self.minimumBPM(statistics, error, unit: bpm))
            }
        }
    }

    nonisolated private static func minimumBPM(_ statistics: HKStatistics?, _ error: Error?, unit: HKUnit) -> Double? {
        if let error {
            debugLog("[HealthKitManager] Heart rate fallback query error: \(error.localizedDescription)")
            return nil
        }
        return statistics?.minimumQuantity()?.doubleValue(for: unit)
    }
}
