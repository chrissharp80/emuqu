import Foundation
import HealthKit
import os

// MARK: - Heart Rate queries and writes

extension HeartRateHealthQueries {
    /// Hard timeout for the daytime-resting-HR query. It's an optional analysis
    /// input awaited inline in morning processing, so it must never stall the
    /// morning if the HealthKit store is slow (see `fetchDaytimeRestingHR`).
    nonisolated static let daytimeRestingHRQueryTimeoutSec: TimeInterval = 4.0

    // MARK: - Read predicate (exclude our own writes)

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

    // MARK: - Daytime Heart Rate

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
    /// none (→ `calculateHRStats` returns nil via its `count >= 10` guard)
    /// rather than freezing the morning on a slow store.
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

    /// Calculate HR statistics from HealthKit samples during a recording
    /// Returns (mean, min, max, nadir time) or nil if insufficient data
    func calculateHRStats(from start: Date, to end: Date) async throws -> HeartRateStats? {
        let samples = try await fetchHeartRateSamples(from: start, to: end)

        guard samples.count >= 10 else {
            debugLog("[HealthKitManager] Insufficient HR samples for stats: \(samples.count)")
            return nil
        }

        let hrValues = samples.map(\.hr)
        let mean = hrValues.reduce(0, +) / Double(hrValues.count)
        let min = hrValues.min() ?? 0
        let max = hrValues.max() ?? 0

        // Find nadir (lowest HR) timestamp
        guard let nadirSample = samples.min(by: { $0.hr < $1.hr }) else {
            return nil
        }
        let nadirTime = nadirSample.date

        return HeartRateStats(mean: mean, min: min, max: max, nadirTime: nadirTime)
    }

    // MARK: - HR Writes

    /// Replace this app's earlier HR or resting-HR export with `samples`
    /// (`HealthSampleReplacer`): the earlier samples in `span` whose
    /// ExternalUUID `matches` are read, the new set is saved, then exactly
    /// those are deleted, so re-analysing a session never doubles its rows in
    /// Apple Health. Only Emuqu's own samples are read, so nothing another
    /// source wrote is touched. Replacements under the same `key` run one at
    /// a time.
    private func replace(
        _ samples: [HKQuantitySample],
        of type: HKQuantityType,
        over span: DateInterval,
        key: String,
        matches: @escaping (String) -> Bool
    ) async throws {
        try await sampleReplacer.replace(samples, HealthSampleReplacement(
            type: type, span: span, timeout: HealthKitAccess.vitalsQueryTimeoutSec,
            label: "heart rate export", serialKey: key, matches: matches,
            writeTimeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec
        ))
    }

    /// Resting-heart-rate replacements share one key: each reaches any
    /// session's resting heart rate within `restingHeartRateNightSpan`.
    nonisolated static let restingHeartRateReplaceKey = "restingHeartRate"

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

    /// Export mean heart rate to Apple Health
    func exportHeartRate(value: Double, at date: Date, sessionId: UUID) async throws {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        // Validate HR is finite (HR computed from RR can
        // be NaN if intervals are zero / corrupted).
        guard value.isFinite else {
            debugLog("[HealthKit] exportHeartRate: refusing non-finite value (\(value))", level: .warning)
            return
        }
        guard let hrType = HKTypes.quantity(.heartRate) else { return }
        let externalUUID = HealthExportIdentity.summary(sessionId: sessionId, metric: .heartRate)
        let sample = HealthSampleFactory.quantitySample(
            type: hrType, value: value, unit: HKUnit.count().unitDivided(by: .minute()), start: date, end: date,
            metadata: HealthExportIdentity.metadata(externalUUID, version: HealthExportIdentity.nextSyncVersion())
        )
        // Exact match: "-hr" must NOT swallow the "-hr-<n>" minute series.
        // Searched 25 hours either side, as the HRV summary is, so a summary
        // exported under an earlier end date (before a trim or re-analysis)
        // is replaced too.
        try await replace(
            sample.map { [$0] } ?? [], of: hrType, over: Self.summarySearchSpan(around: date), key: sessionId.uuidString
        ) { $0 == externalUUID }
    }

    /// `date` ± 25 hours, where a session's heart-rate summary exported under
    /// another end date is searched for. The match is the session's exact
    /// identity, so the wide window reaches nothing else.
    nonisolated static func summarySearchSpan(around date: Date) -> DateInterval {
        let padding: TimeInterval = 25 * 3600
        return DateInterval(start: date.addingTimeInterval(-padding), end: date.addingTimeInterval(padding))
    }

    /// Export a night's resting heart rate to Apple Health.
    ///
    /// One per night: any resting heart rate Emuqu wrote within
    /// `restingHeartRateNightSpan` of this one, for this session or another
    /// overnight reading of the same night, is replaced by it.
    func exportRestingHeartRate(value: Double, at date: Date, sessionId: UUID) async throws {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        guard let rhrType = HKTypes.quantity(.restingHeartRate) else { return }
        let externalUUID = HealthExportIdentity.summary(sessionId: sessionId, metric: .restingHeartRate)
        guard let sample = HealthSampleFactory.quantitySample(
            type: rhrType, value: value, unit: HKUnit.count().unitDivided(by: .minute()), start: date, end: date,
            metadata: HealthExportIdentity.metadata(externalUUID, version: HealthExportIdentity.nextSyncVersion())
        ) else {
            debugLog("[HealthKit] exportRestingHeartRate: refusing non-finite value (\(value))", level: .warning)
            return
        }
        try await replace(
            [sample], of: rhrType, over: Self.restingHeartRateSearchSpan(around: date),
            key: Self.restingHeartRateReplaceKey, matches: Self.isRestingHeartRateSummary
        )
    }

    /// Remove the resting heart rate an earlier export wrote for a session
    /// that no longer writes one (a quick reading or a nap). Searched over the
    /// same ±`restingHeartRateNightSpan` the export writes over, so one
    /// exported under a different end date is found too.
    func removeExportedRestingHeartRate(at date: Date, sessionId: UUID) async throws {
        guard access.isAvailable, let rhrType = HKTypes.quantity(.restingHeartRate) else { return }
        let externalUUID = HealthExportIdentity.summary(sessionId: sessionId, metric: .restingHeartRate)
        try await replace(
            [], of: rhrType, over: Self.restingHeartRateSearchSpan(around: date), key: Self.restingHeartRateReplaceKey
        ) { $0 == externalUUID }
    }

    /// Delete every heart-rate sample a session deleted forever exported: the
    /// summary and the minute series (`HealthExportIdentity.belongsToSession`).
    /// `start...end` is the recording's span; the search reaches 25 hours
    /// past either end, which covers both shapes, as the HRV removal does. It
    /// runs as a replacement with nothing to save, so it waits for an export
    /// of the same session still running. Errors propagate.
    func removeExportedHeartRate(sessionId: UUID, from start: Date, to end: Date) async throws {
        guard access.isAvailable, let hrType = HKTypes.quantity(.heartRate) else { return }
        let padding: TimeInterval = 25 * 3600
        let span = DateInterval(start: start.addingTimeInterval(-padding), end: end.addingTimeInterval(padding))
        try await replace([], of: hrType, over: span, key: sessionId.uuidString) {
            HealthExportIdentity.belongsToSession($0, sessionId: sessionId, metric: .heartRate)
        }
    }

    /// `date` ± `restingHeartRateNightSpan`, where a night's resting heart
    /// rate is searched for.
    nonisolated static func restingHeartRateSearchSpan(around date: Date) -> DateInterval {
        DateInterval(start: date.addingTimeInterval(-restingHeartRateNightSpan), end: date.addingTimeInterval(restingHeartRateNightSpan))
    }

    /// Two overnight readings whose resting heart rates are dated within this
    /// span of each other are the same night. Consecutive nights end about a
    /// day apart, so a night never replaces the one before it.
    nonisolated static let restingHeartRateNightSpan: TimeInterval = 12 * 3600

    /// Whether an ExternalUUID is a session's resting-heart-rate summary
    /// (`HealthExportIdentity.summary(sessionId:metric: .restingHeartRate)`).
    nonisolated static func isRestingHeartRateSummary(_ externalUUID: String) -> Bool {
        let suffix = "-\(HealthExportIdentity.Metric.restingHeartRate.rawValue)"
        guard externalUUID.hasSuffix(suffix) else { return false }
        return UUID(uuidString: String(externalUUID.dropLast(suffix.count))) != nil
    }

    // MARK: - Heart Rate Series Export

    /// Export minute-level heart rate as individual discrete samples.
    ///
    /// Not `HKQuantitySeriesSampleBuilder` — Apple's "efficient" API that
    /// packages many readings under one logical sample. That works at the
    /// storage layer but the iOS Health app's "Show All Data" list counts a
    /// series as **one entry**: users see a single row and report "you only
    /// write one data point" even though it contains ~480 minute-level
    /// readings inside.
    ///
    /// Writing individual `HKQuantitySample` objects (one per minute), the way
    /// the HRV series (`exportHRV`) does, makes every minute visible as its own sample
    /// in the list. Storage cost is negligible for ~480 samples/night.
    /// `internal` so HealthWriteAndObserve+Sleep.swift's `exportSessionMetrics`
    /// can call this across files.
    func exportHeartRateSeries(
        from rrPoints: [RRPoint],
        sessionStart: Date,
        sessionId: UUID
    ) async throws {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        guard let hrType = HKTypes.quantity(.heartRate) else { return }
        let samples = Self.minuteHRSamples(
            rrPoints: rrPoints, hrType: hrType, sessionStart: sessionStart, sessionId: sessionId,
            version: HealthExportIdentity.nextSyncVersion()
        )
        // The cleanup covers this session's earlier export wherever it ran,
        // not just the span of the new samples: a re-analysis that trimmed
        // the night (or left no minutes at all) must not leave the old rows
        // beside the new ones. Matching is by this session's identity, so
        // the wide window touches nothing else. The HRV search covers the
        // same window (an hour before the start through a day after).
        let cleanupEnd = max(samples.last?.endDate ?? sessionStart, sessionStart.addingTimeInterval(24 * 3600))
        let span = DateInterval(start: sessionStart.addingTimeInterval(-3600), end: cleanupEnd)
        try await replace(samples, of: hrType, over: span, key: sessionId.uuidString) {
            HealthExportIdentity.isSeriesMember($0, sessionId: sessionId, metric: .heartRate)
        }
        debugLog("[HealthKit Export] Wrote \(samples.count) minute-level HR samples")
    }

    /// One HR value per minute, computed from the valid RR intervals inside
    /// that minute. Minutes with fewer than two beats, or with no valid RR at
    /// all, are skipped — and skipped minutes do NOT consume a sample index, so
    /// the ExternalUUID suffixes stay contiguous. Minutes are laid on each
    /// beat's `exportTimeMs`, so a streamed night's samples after a dropped
    /// stretch keep their real time.
    nonisolated private static func minuteHRSamples(
        rrPoints: [RRPoint],
        hrType: HKQuantityType,
        sessionStart: Date,
        sessionId: UUID,
        version: Int
    ) -> [HKQuantitySample] {
        let endMs = rrPoints.map(\.exportTimeMs).max() ?? 0
        let minuteMs: Int64 = 60 * 1000
        var samples: [HKQuantitySample] = []
        var windowStart: Int64 = 0
        while windowStart < endMs {
            let windowEnd = windowStart + minuteMs
            let windowPoints = rrPoints.filter { $0.exportTimeMs >= windowStart && $0.exportTimeMs < windowEnd }
            let sample = meanHR(of: windowPoints).flatMap { hr in
                hrSample(
                    hr, type: hrType, sessionStart: sessionStart, sessionId: sessionId, version: version,
                    index: samples.count, windowMs: windowStart..<windowEnd
                )
            }
            if let sample { samples.append(sample) }
            windowStart += minuteMs
        }
        return samples
    }

    /// The sample for one minute: `windowMs` is the minute as milliseconds
    /// from `sessionStart`, from its first millisecond up to the next minute's.
    nonisolated private static func hrSample(
        _ hr: Double, type: HKQuantityType, sessionStart: Date, sessionId: UUID, version: Int,
        index: Int, windowMs: Range<Int64>
    ) -> HKQuantitySample? {
        HealthSampleFactory.quantitySample(
            type: type,
            value: hr,
            unit: HKUnit.count().unitDivided(by: .minute()),
            start: sessionStart.addingTimeInterval(Double(windowMs.lowerBound) / 1000),
            end: sessionStart.addingTimeInterval(Double(windowMs.upperBound) / 1000),
            metadata: HealthExportIdentity.metadata(
                HealthExportIdentity.seriesMember(sessionId: sessionId, metric: .heartRate, index: index), version: version
            )
        )
    }

    /// Mean HR over the minute's beats that pass the valid-range check and
    /// the in-app ectopic gate (`TimeDomainAnalyzer.filterEctopicBeats`).
    nonisolated private static func meanHR(of windowPoints: [RRPoint]) -> Double? {
        guard windowPoints.count >= 2 else { return nil }
        let validRRs = TimeDomainAnalyzer.filterEctopicBeats(
            windowPoints.map { Double($0.rr_ms) }.filter { HRVConstants.RRInterval.isValid(Int($0)) }
        )
        guard !validRRs.isEmpty else { return nil }
        return 60000.0 / (validRRs.reduce(0, +) / Double(validRRs.count))
    }
}
