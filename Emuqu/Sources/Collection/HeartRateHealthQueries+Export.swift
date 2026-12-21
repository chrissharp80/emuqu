// Writing heart rate and resting heart rate back to Apple Health: the
// minute-level series, the nightly resting value, and removing earlier exports.

import Foundation
import HealthKit
import os

extension HeartRateHealthQueries {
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
