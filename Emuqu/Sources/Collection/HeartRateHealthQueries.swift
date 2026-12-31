import Foundation
import HealthKit
import os

/// HealthKit's heart rate: reading night windows and daytime resting HR,
/// computing the stats the morning pipeline needs, and writing HR and resting
/// HR back.
///
/// A value over the parts it uses: queries run through `access`, and
/// exports replace their samples through `sampleReplacer`.
@MainActor
struct HeartRateHealthQueries {
    let access: HealthKitAccess
    let sampleReplacer: HealthSampleReplacer

}

extension HeartRateHealthQueries {
    /// Hard timeout for the daytime-resting-HR query. It's an optional analysis
    /// input awaited inline in morning processing, so it must never stall the
    /// morning if the HealthKit store is slow (see `fetchDaytimeRestingHR`).
    nonisolated static let daytimeRestingHRQueryTimeoutSec: TimeInterval = 4.0

    /// Predicate that excludes HR/RHR samples written by this
    /// app itself. Mirrors `sleepReadExcludingOwnWrites`. The
    /// app WRITES heart rate (`exportHeartRate` / `exportHeartRateSeries`)
    /// and resting heart rate (`exportRestingHeartRate`) back to HealthKit
    /// when export is enabled. Every HR/RHR READ must therefore exclude
    /// `HKSource.default()` (this app), or it reads its own derived values
    /// back in as "ground truth" — the same circular contamination the
    /// sleep reads already guard against (e.g. a min-HR fallback picks up
    /// our own minute-level series, or the daily RHR read returns the RHR
    /// we exported last night instead of the Watch's authoritative value).
    /// AND this with the date-range predicate before any HR read.
    func hrReadExcludingOwnWrites(dateRange: NSPredicate) -> NSPredicate {
        let ownSourcePredicate = HKQuery.predicateForObjects(from: Set([HKSource.default()]))
        let notFromUs = NSCompoundPredicate(notPredicateWithSubpredicate: ownSourcePredicate)
        return NSCompoundPredicate(andPredicateWithSubpredicates: [dateRange, notFromUs])
    }

    /// Fetch daytime resting heart rate for HR dip calculation
    /// Uses median HR from afternoon/evening of the day before the sleep recording
    /// This provides a stable "awake resting" baseline for nocturnal dip calculation
    /// - Parameter sleepDate: The date of the sleep recording (morning wake time)
    /// - Returns: Median daytime resting HR in bpm, or nil if insufficient data
    func fetchDaytimeRestingHR(for sleepDate: Date) async throws -> Double? {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        guard let hrType = HKTypes.quantity(.heartRate) else { return nil }
        let samples = try await daytimeHRSamples(hrType: hrType, sleepDate: sleepDate)
        guard samples.count >= 10 else {
            debugLog("[HealthKitManager] Insufficient HR samples for daytime resting HR: \(samples.count)")
            return nil
        }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        // Median for robustness against spikes (activity, stress, etc.)
        return Statistics.median(samples.map { $0.quantity.doubleValue(for: bpm) })
    }

    /// Query daytime resting HR from the user's configured awake window before
    /// sleep. This captures "awake resting" periods while avoiding morning
    /// grogginess and late-night wind-down; the window is derived from the
    /// sleep schedule.
    ///
    /// Excludes our own HR writes.
    ///
    /// Bounded via the shared `runBoundedThrowingQuery` wrapper (single source
    /// of truth for timeout + access.store.stop + resume-once). `HKSampleQuery`
    /// has no built-in timeout, and at wake the HealthKit store is busy
    /// ingesting the Watch's overnight data, so this query can hang for
    /// 19 SECONDS before returning "insufficient samples", and since it's
    /// awaited inline in the morning HRV analysis that would stall the whole
    /// morning and freeze the record screen mid-transition.
    /// Daytime resting HR is an OPTIONAL refinement to the ANS metrics — the
    /// analysis is fully valid without it — so the read is bounded rather
    /// than making the user wait on a busy store. A timeout throws
    /// `queryTimedOut`, so the analysis keeps the value it already has
    /// instead of reading the busy store as no daytime heart rate.
    private func daytimeHRSamples(hrType: HKQuantityType, sleepDate: Date) async throws -> [HKQuantitySample] {
        let datePredicate = HKQuery.predicateForSamples(
            withStart: access.sleepSchedule.daytimeHRStart(relativeTo: sleepDate),
            end: access.sleepSchedule.daytimeHREnd(relativeTo: sleepDate),
            options: .strictStartDate
        )
        return try await boundedHRSamples(
            hrType: hrType,
            predicate: hrReadExcludingOwnWrites(dateRange: datePredicate),
            timeout: Self.daytimeRestingHRQueryTimeoutSec,
            onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut("daytime heart rate")) }
        )
    }

    /// Ascending, unbounded-limit HR read; `onTimeout` gives the result when
    /// the store doesn't answer within `timeout` (no samples unless the
    /// caller says otherwise).
    private func boundedHRSamples(
        hrType: HKQuantityType, predicate: NSPredicate, timeout: TimeInterval,
        onTimeout: @escaping @Sendable () -> Result<[HKQuantitySample], Error> = { .success([]) }
    ) async throws -> [HKQuantitySample] {
        try await access.runBoundedThrowingQuery(
            timeout: timeout,
            makeQuery: { resolve in
                HKSampleQuery(
                    sampleType: hrType,
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
                ) { _, results, error in
                    resolve(Self.quantityResult(results, error))
                }
            },
            onTimeout: onTimeout
        )
    }

    /// Fetch heart rate samples during a recording period with detailed metadata
    /// Returns array of (timestamp, HR, source app, interval) tuples
    /// Useful for understanding HR sampling patterns and data sources
    ///
    /// Excludes our own HR writes. With export on,
    /// the recording window overlaps the minute-level HR series WE wrote for
    /// that same session, so an unfiltered read would treat our derived HR as
    /// additional ground-truth samples.
    ///
    /// Bounded read (single source of truth). A night-window HR read feeds
    /// nadir/stat analysis in the morning pipeline; on timeout proceed with
    /// none rather than freezing the morning on a slow store.
    func fetchHeartRateSamplesDetailed(from start: Date, to end: Date) async throws -> [HeartRateSample] {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        guard let hrType = HKTypes.quantity(.heartRate) else { return [] }
        let datePredicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let samples = try await boundedHRSamples(
            hrType: hrType,
            predicate: hrReadExcludingOwnWrites(dateRange: datePredicate),
            timeout: HealthKitAccess.sleepQueryTimeoutSec
        )
        return Self.detailedSamples(samples)
    }

    /// Build detailed sample data with source and interval information. Source
    /// prefers the bundle ID and falls back to the human-readable source name.
    nonisolated private static func detailedSamples(_ samples: [HKQuantitySample]) -> [HeartRateSample] {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        var detailedSamples: [HeartRateSample] = []
        var previousDate: Date?
        for sample in samples {
            let date = sample.startDate
            detailedSamples.append(HeartRateSample(
                date: date,
                hr: sample.quantity.doubleValue(for: bpm),
                source: HealthSourceLabel.nonPersonal(sample.sourceRevision),
                interval: previousDate.map { date.timeIntervalSince($0) }
            ))
            previousDate = date
        }
        return detailedSamples
    }

    /// Fetch heart rate samples during a recording period
    /// Returns array of (timestamp, HR) tuples for all HR samples in the time range
    /// Useful for calculating nadir HR and HR statistics from Apple Watch data
    func fetchHeartRateSamples(from start: Date, to end: Date) async throws -> [(date: Date, hr: Double)] {
        let detailed = try await fetchHeartRateSamplesDetailed(from: start, to: end)
        return detailed.map { (date: $0.date, hr: $0.hr) }
    }

    /// Heart rate over a night window for a sleep estimate. Throws when the
    /// read failed or did not answer within `sleepQueryTimeoutSec`
    /// (`queryTimedOut`), so a busy store is not read as a night with no
    /// heart rate.
    func overnightHeartRateSamples(from start: Date, to end: Date) async throws -> [(date: Date, hr: Double)] {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        guard let hrType = HKTypes.quantity(.heartRate) else { return [] }
        let datePredicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let samples = try await boundedHRSamples(
            hrType: hrType,
            predicate: hrReadExcludingOwnWrites(dateRange: datePredicate),
            timeout: HealthKitAccess.sleepQueryTimeoutSec,
            onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut("overnight heart rate")) }
        )
        return Self.detailedSamples(samples).map { (date: $0.date, hr: $0.hr) }
    }

    /// Heart rate for a workout that is about to be archived: nil when the
    /// read failed or timed out, so the caller can try again rather than keep
    /// a workout with no heart rate; none when the app may not read it.
    func answeredHeartRateSamples(from start: Date, to end: Date) async -> [(date: Date, hr: Double)]? {
        guard access.isAvailable, let hrType = HKTypes.quantity(.heartRate) else { return [] }
        let predicate = hrReadExcludingOwnWrites(dateRange: HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate))
        let samples: [HKQuantitySample]? = await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: hrType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, results, error in
                resolve(Self.answeredSamples(results, error))
            }
        }
        return samples.map { Self.detailedSamples($0).map { (date: $0.date, hr: $0.hr) } }
    }

    /// The samples, none when the app may not read them, or nil for any other
    /// error.
    nonisolated static func answeredSamples(_ results: [HKSample]?, _ error: (any Error)?) -> [HKQuantitySample]? {
        if let error, !TrainingHealthQueries.answersAsNone(error) { return nil }
        return results as? [HKQuantitySample] ?? []
    }

    /// HKSampleQuery hands back (results, error); exactly one is meaningful.
    nonisolated static func sampleResult(_ results: [HKSample]?, _ error: Error?) -> Result<[HKSample], Error> {
        if let error { return .failure(error) }
        return .success(results ?? [])
    }

    /// Same shape, narrowed to quantity samples for the HR reads.
    nonisolated static func quantityResult(_ results: [HKSample]?, _ error: Error?) -> Result<[HKQuantitySample], Error> {
        if let error { return .failure(error) }
        return .success(results as? [HKQuantitySample] ?? [])
    }
}
