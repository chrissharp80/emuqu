import Foundation
import HealthKit

/// HealthKit queries about sleep: last night's night, a named window, daytime
/// naps, the additional-sleep search, and the two heart-rate-derived estimates
/// used on nights the watch recorded nothing.
///
/// Reads only. Sleep EXPORT, trend analysis and the sleep observers live in
/// `HealthWriteAndObserve+Sleep.swift`; they write and observe, which is a
/// different job with different failure modes.
///
/// A value over the parts it uses: queries run through `access`, and the
/// heart-rate-derived estimates read `heartRate`.
@MainActor
struct SleepHealthQueries {
    let access: HealthKitAccess
    let heartRate: HeartRateHealthQueries

}

extension SleepHealthQueries {
    /// Predicate that excludes samples written by this app itself. Required
    /// on every sleep READ because we ALSO WRITE sleep back to HealthKit
    /// (via `exportSleepToHealthKit`). Without this, the app reads its own
    /// previously-derived sleep windows back in as "ground truth" — a
    /// circular contamination that shifts boundaries further on each cycle
    /// (e.g. the Watch said 10:18 PM sleep start, we wrote back 8:00 PM,
    /// next morning we read 8:00 PM as "truth" and drift further).
    ///
    /// NSCompoundPredicate(AND) this with the date-range predicate before
    /// running any HKSampleQuery for sleepAnalysis reads.
    func sleepReadExcludingOwnWrites(dateRange: NSPredicate) -> NSPredicate {
        let ownSourcePredicate = HKQuery.predicateForObjects(from: Set([HKSource.default()]))
        let notFromUs = NSCompoundPredicate(notPredicateWithSubpredicate: ownSourcePredicate)
        return NSCompoundPredicate(andPredicateWithSubpredicates: [dateRange, notFromUs])
    }

    /// Fetch sleep data for last night (or most recent sleep session)
    /// - Parameter referenceDate: Anchor date for "last night" lookup. Defaults to now (today's morning).
    ///   For historical sessions, pass the session's end date so the correct night is queried.
    func fetchLastNightSleep(relativeTo referenceDate: Date = Date()) async throws -> SleepData {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        guard let sleepType = HKTypes.category(.sleepAnalysis) else {
            throw HealthKitManager.HealthKitError.typeUnavailable("sleepAnalysis")
        }
        let morning = Calendar.current.startOfDay(for: referenceDate)
        let window = DateInterval(
            start: access.sleepSchedule.overnightWindowStart(relativeTo: morning),
            end: access.sleepSchedule.overnightWindowEnd(relativeTo: morning)
        )
        let allSamples = try await lastNightSamples(
            sleepType: sleepType, windowStart: window.start, windowEnd: min(window.end, Date())
        )
        let splitGap = SleepMergingConfig.defaultProcessing(settings: access.settingsProvider()).awakeGapSplitMinutes
        let context = Self.lastNightContext(samples: allSamples, window: window, splitGapMinutes: splitGap)
        return await Self.resolvedOffMain(context)
    }

    /// Classification runs over every sample and, with RR, the whole night of
    /// beats — detached, because this type is main-actor isolated.
    nonisolated private static func processOffMain(
        _ samples: [HKCategorySample], recordingStart: Date, recordingEnd: Date, config: SleepMergingConfig,
        rrPoints: [RRPoint]?, autoSleepExtension: SleepResolver.AutoSleepExtension?, rrStart: Date?
    ) async -> SleepData {
        await Task.detached(priority: .userInitiated) {
            SleepMergingPipeline.processForRecording(
                samples: samples, recordingStart: recordingStart, recordingEnd: recordingEnd,
                config: config, rrPoints: rrPoints, autoSleepExtension: autoSleepExtension, rrStart: rrStart
            )
        }.value
    }

    /// Resolving a night walks every sample, and with RR a whole night of
    /// beats; this type is main-actor isolated, so the work is detached.
    nonisolated static func resolvedOffMain(_ context: SleepResolver.Context) async -> SleepData {
        await Task.detached(priority: .userInitiated) { SleepResolver.resolve(context).sleepData }.value
    }

    nonisolated private static func lastNightContext(
        samples: [HKCategorySample], window: DateInterval, splitGapMinutes: Int
    ) -> SleepResolver.Context {
        SleepResolver.Context(
            sessionBounds: nil,
            linkedSessionBounds: [],
            watchSamples: samples,
            rrPoints: [],
            bedtimeWindow: window,
            enhanceWithRR: false,
            autoSleepExtension: nil,
            fallbackDate: samples.first?.endDate ?? Date(),
            splitGapMinutes: splitGapMinutes
        )
    }

    /// Drops `.strictStartDate` for this window-anchored read.
    /// `.strictStartDate` excludes any sleep stage that STARTED
    /// before the overnight window opened (e.g. an asleep segment that began
    /// just before `windowStart`), truncating the first stage of the night. The
    /// default (overlap) predicate includes samples that merely intersect the
    /// window, and the resolver clips stages to the bedtime bounds anyway, so
    /// the early stage is counted without bleeding outside the window.
    private func lastNightSamples(sleepType: HKCategoryType, windowStart: Date, windowEnd: Date) async throws -> [HKCategorySample] {
        let datePredicate = HKQuery.predicateForSamples(withStart: windowStart, end: windowEnd, options: [])
        return try await executeSleepQuery(
            sleepType: sleepType,
            predicate: sleepReadExcludingOwnWrites(dateRange: datePredicate),
            sort: NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        )
    }

    /// Fetch sleep data for a specific recording session
    /// Uses Apple's sleep data as the authoritative source - no truncation
    /// The recording times are used only to identify which sleep session is relevant
    /// When rrPoints are provided, HR analysis validates HealthKit boundaries and computes RMSSD quality metrics
    ///
    /// Always resolved through the recording's own pipeline (settings-based
    /// merging config, recording-anchored search window), never from the
    /// observer's schedule-window cache, so the same recording resolves to the
    /// same sleep whether or not the observer has run first. A sample read that times out throws
    /// `queryTimedOut` rather than resolving the night without the Watch.
    func fetchSleepData(
        for recordingStart: Date,
        recordingEnd: Date,
        rrPoints: [RRPoint]? = nil,
        autoSleepExtension: SleepResolver.AutoSleepExtension? = nil,
        rrStart: Date? = nil
    ) async throws -> SleepData {
        guard access.isAvailable else { throw HealthKitManager.HealthKitError.notAvailable }
        // When an AutoSleep extension is present, pull samples through the
        // extension's end so post-session stages are available to the resolver.
        let queryEnd = autoSleepExtension.map { max(recordingEnd, $0.bounds.end) } ?? recordingEnd
        let samples = try await querySleepSamples(recordingStart: recordingStart, recordingEnd: queryEnd)
        let config = SleepMergingConfig.fromSettings(recordingStart: recordingStart, settings: access.settingsProvider())
        let resolved = await Self.processOffMain(
            samples, recordingStart: recordingStart, recordingEnd: recordingEnd,
            config: config, rrPoints: rrPoints, autoSleepExtension: autoSleepExtension, rrStart: rrStart
        )
        guard plausibleForRecording(resolved, recordingStart: recordingStart, recordingEnd: recordingEnd, autoSleepExtension: autoSleepExtension) else {
            return .empty
        }
        warmSleepCache(resolved, rrPoints: rrPoints, autoSleepExtension: autoSleepExtension)
        return resolved
    }

    /// Opportunistically warm the cache so the next read is fast even when the
    /// observer hasn't fired yet (cold start, fresh install).
    private func warmSleepCache(_ resolved: SleepData, rrPoints: [RRPoint]?, autoSleepExtension: SleepResolver.AutoSleepExtension?) {
        guard resolved.nightSleepMinutes > 0, rrPoints == nil, autoSleepExtension == nil else { return }
        SleepDataCache.write(resolved)
    }

    /// Query HealthKit for sleep analysis samples within the overnight window.
    ///
    /// Reads ONLY real, non-own sleep sources (Apple Watch / iPhone), excluding
    /// the app's own HR-estimated mirror — exactly like AutoSleep's "Apple Sleep
    /// Stages" mode reads Apple's samples as-is.
    ///
    /// Deliberately NO "all-sources fallback." Such a fallback fires
    /// whenever the real Watch samples haven't finished syncing
    /// at wake (the COMMON case — the Watch syncs a few minutes late), and
    /// returns the app's OWN prior HR-estimate as the night's sleep. The
    /// morning sleep is then wrong until the user opens Apple Health (forcing
    /// the Watch to sync) and refreshes, and that refresh re-picks the HRV
    /// window and moves the score. A strap-recorded night
    /// with no Watch sleep is still covered by the resolver's RR-inference
    /// path, so this never leaves a recorded night sleepless.
    private func querySleepSamples(recordingStart: Date, recordingEnd: Date) async throws -> [HKCategorySample] {
        guard let sleepType = HKTypes.category(.sleepAnalysis) else {
            throw HealthKitManager.HealthKitError.typeUnavailable("sleepAnalysis")
        }
        let searchStart = access.sleepSchedule.overnightWindowStart(relativeTo: recordingStart)
        let scheduleEnd = access.sleepSchedule.overnightWindowEnd(relativeTo: recordingStart)
        let mergeBasedEnd = recordingEnd.addingTimeInterval(access.settingsProvider().effectiveMergeGapSeconds)
        let searchEnd = max(scheduleEnd, mergeBasedEnd)
        let datePredicate = HKQuery.predicateForSamples(withStart: searchStart, end: searchEnd, options: [])
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let sleepSamples = try await executeSleepQuery(
            sleepType: sleepType,
            predicate: sleepReadExcludingOwnWrites(dateRange: datePredicate),
            sort: sortDescriptor
        )
        logSleepDiag("excl-own", sleepSamples, window: (searchStart, searchEnd))
        return sleepSamples
    }

    /// Run one sleep-sample query and return its category samples (empty on
    /// none). A query HealthKit has not answered within
    /// `sleepQueryTimeoutSec` throws `queryTimedOut`: an empty result would
    /// read as "the Watch logged no sleep" and resolve the night without it.
    func executeSleepQuery(
        sleepType: HKCategoryType,
        predicate: NSPredicate,
        sort: NSSortDescriptor
    ) async throws -> [HKCategorySample] {
        try await access.runBoundedThrowingQuery(
            timeout: HealthKitAccess.sleepQueryTimeoutSec,
            makeQuery: { resolve in
                HKSampleQuery(
                    sampleType: sleepType,
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [sort]
                ) { _, results, error in
                    resolve(HealthWriteAndObserve.categoryResult(results, error))
                }
            },
            onTimeout: { .failure(HealthKitManager.HealthKitError.queryTimedOut("sleep samples")) }
        )
    }

    /// SLEEP-DIAG — a DENIED HealthKit read returns 0
    /// samples with NO error, indistinguishable in code from "no data exists".
    /// Log what came back per query so we can tell a permission/predicate miss
    /// (returned=0) from a mapping rejection (returned>0 but all filtered) or a
    /// source-exclusion miss (excl-own=0 but all-sources>0). Grep [SLEEP-DIAG].
    ///
    /// Sources are told apart by hardware model and app, with a sample count
    /// each, never by the source's name: Apple Health names a device after
    /// its owner ("<first name>'s Apple Watch"), and this log is exportable.
    private func logSleepDiag(_ tag: String, _ samples: [HKCategorySample], window: (Date, Date)) {
        let sourceCounts = Dictionary(grouping: samples, by: { Self.diagSourceLabel($0.sourceRevision) })
            .map { "\($0.key)×\($0.value.count)" }.sorted().joined(separator: ", ")
        let valueHistogram = Dictionary(grouping: samples, by: { $0.value }).mapValues(\.count)
        debugLog("[SLEEP-DIAG] querySleepSamples(\(tag)) window=\(window.0)…\(window.1) returned=\(samples.count) sources=[\(sourceCounts)] values=\(valueHistogram)")
    }

    /// A sample source as the diagnostics log names it: the hardware model
    /// (`Watch6,1`) and the writing app's bundle identifier. Apple's own
    /// per-device identifier (`com.apple.health.<UUID>`) is cut to its prefix.
    nonisolated static func diagSourceLabel(_ revision: HKSourceRevision) -> String {
        let bundle = revision.source.bundleIdentifier
        let app = bundle.hasPrefix("com.apple.health.") ? "com.apple.health" : bundle
        return "\(revision.productType ?? "unknown")/\(app)"
    }
}

/// CHOKE POINT against HealthKit grafting a foreign night's
/// sleep onto a short recording. HealthKit returns whole sleep blocks
/// within a broad look-back window; for a short pre-sleep clip it can hand
/// back the *following* night's full block. Reject any resolved block that
/// doesn't plausibly belong to THIS recording so no caller — morning
/// processing, acceptance, reanalysis, backfill — can attach it, fabricate
/// hours of sleep, mis-date the session, or trip the archive integrity hash.
/// Skipped when an AutoSleep extension is requested (the user deliberately
/// opted into sleep beyond the recording window).
private func plausibleForRecording(
    _ resolved: HealthKitManager.SleepData,
    recordingStart: Date,
    recordingEnd: Date,
    autoSleepExtension: SleepResolver.AutoSleepExtension?
) -> Bool {
    guard resolved.nightSleepMinutes > 0, autoSleepExtension == nil,
          !resolved.plausiblyBelongsToRecording(start: recordingStart, end: recordingEnd)
    else { return true }
    debugLog("[Sleep] Resolved \(resolved.nightSleepMinutes)m sleep does not overlap recording (\(Int(recordingEnd.timeIntervalSince(recordingStart) / 60))m) — returning empty (implausible attach blocked)", level: .warning)
    return false
}
