import Foundation
import HealthKit

// MARK: - Sleep queries and estimation
//
// Export, trend analysis and the sleep observers are in `+SleepTrends.swift`:
// those write and observe, this one reads.

extension SleepHealthQueries {
    // MARK: - Sleep Data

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

    // MARK: - Sleep Data Pipeline Helpers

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
    private func executeSleepQuery(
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

    /// The qualifying daytime nap for the waking day that led into the night
    /// anchored at `nightAnchor` (the overnight recording start / bedtime):
    /// its minutes and when each episode ran, so the screens can show where
    /// the nap minutes came from. Reads HealthKit `sleepAnalysis` over the
    /// daytime nap window (`SleepSchedule.daytimeNapWindow`), excludes the
    /// app's own HR-estimated writes, groups samples into nap episodes, unions
    /// each episode's intervals (so overlapping stage samples aren't
    /// double-counted), and counts only episodes at least
    /// `napMinimumMinutesToCount` long.
    ///
    /// Deliberately separate from the overnight query: nap minutes feed the
    /// recovery score's DURATION component only, never the night's
    /// architecture (efficiency / fragmentation / cycles / stage %). `.none`
    /// when HealthKit is unavailable, the app may not read sleep, or there is
    /// no qualifying nap. Throws when the query failed or timed out, so a
    /// caller that keeps the night's sleep does not keep it without a nap it
    /// may have had.
    func fetchDaytimeNap(nightAnchoredAt nightAnchor: Date) async throws -> NapCredit {
        guard access.isAvailable, let sleepType = HKTypes.category(.sleepAnalysis) else { return NapCredit.none }
        let window = access.sleepSchedule.daytimeNapWindow(relativeTo: nightAnchor)
        guard window.end > window.start else { return NapCredit.none }
        let samples = try await napSamples(sleepType: sleepType, window: window)
        let intervals = Self.asleepIntervals(samples, clippedTo: window)
        let gap = TimeInterval(SleepConstants.napEpisodeGapMinutes * 60)
        let floor = TimeInterval(SleepConstants.napMinimumMinutesToCount * 60)
        let minutes = Self.qualifyingNapMinutes(asleepIntervals: intervals, episodeGapSeconds: gap, floorSeconds: floor)
        guard minutes > 0 else { return NapCredit.none }
        return NapCredit(
            minutes: minutes,
            episodes: Self.qualifyingNapEpisodes(asleepIntervals: intervals, episodeGapSeconds: gap, floorSeconds: floor)
        )
    }

    /// The same nap, but nil when it could not be read (the query failed or
    /// timed out), so a caller that records "checked" can tell "no nap"
    /// (`.none`) from "don't know".
    func fetchDaytimeNapIfReadable(nightAnchoredAt nightAnchor: Date) async -> NapCredit? {
        do {
            return try await fetchDaytimeNap(nightAnchoredAt: nightAnchor)
        } catch {
            debugLog("[HealthKitManager] Daytime nap read unanswered: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    private func napSamples(sleepType: HKCategoryType, window: (start: Date, end: Date)) async throws -> [HKCategorySample] {
        let datePredicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        do {
            return try await executeSleepQuery(
                sleepType: sleepType,
                predicate: sleepReadExcludingOwnWrites(dateRange: datePredicate),
                sort: sort
            )
        } catch {
            return try Self.napSamples(failedWith: error)
        }
    }

    /// No samples for an error that answers the read with none
    /// (`TrainingHealthQueries.answersAsNone`); any other error is rethrown.
    nonisolated static func napSamples(failedWith error: any Error) throws -> [HKCategorySample] {
        guard TrainingHealthQueries.answersAsNone(error) else { throw error }
        return []
    }

    /// Asleep intervals only (drops inBed / awake), clipped to the nap window.
    nonisolated private static func asleepIntervals(_ samples: [HKCategorySample], clippedTo window: (start: Date, end: Date)) -> [(start: Date, end: Date)] {
        let asleepValues: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]
        return samples
            .filter { asleepValues.contains($0.value) }
            .compactMap { sample in
                let s = max(sample.startDate, window.start)
                let e = min(sample.endDate, window.end)
                return e > s ? (start: s, end: e) : nil
            }
            .sorted { $0.start < $1.start }
    }

    /// Pure episode-aware nap aggregation, factored out of `fetchDaytimeNap`
    /// for testability. Groups asleep intervals into episodes separated by gaps
    /// longer than `episodeGapSeconds`, unions each episode's intervals so
    /// overlapping stage samples count once, and returns the total minutes across
    /// only those episodes that individually reach `floorSeconds`.
    nonisolated static func qualifyingNapMinutes(
        asleepIntervals: [(start: Date, end: Date)],
        episodeGapSeconds: TimeInterval,
        floorSeconds: TimeInterval
    ) -> Int {
        let intervals = asleepIntervals
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard !intervals.isEmpty else { return 0 }
        var totalSeconds: TimeInterval = 0
        var episode: [(start: Date, end: Date)] = []
        var lastEnd: Date?
        for iv in intervals {
            if let prevEnd = lastEnd, iv.start.timeIntervalSince(prevEnd) > episodeGapSeconds {
                totalSeconds += episodeSeconds(episode, floorSeconds: floorSeconds)
                episode.removeAll()
            }
            episode.append(iv)
            lastEnd = max(lastEnd ?? iv.end, iv.end)
        }
        totalSeconds += episodeSeconds(episode, floorSeconds: floorSeconds)
        return Int(totalSeconds / 60)
    }

    /// When each qualifying nap episode ran: the first asleep moment to the
    /// last, for every episode `qualifyingNapMinutes` counts, grouped and
    /// floored the same way.
    nonisolated static func qualifyingNapEpisodes(
        asleepIntervals: [(start: Date, end: Date)],
        episodeGapSeconds: TimeInterval,
        floorSeconds: TimeInterval
    ) -> [DateInterval] {
        let intervals = asleepIntervals
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var episodes: [[(start: Date, end: Date)]] = []
        var lastEnd: Date?
        for iv in intervals {
            if let prevEnd = lastEnd, iv.start.timeIntervalSince(prevEnd) <= episodeGapSeconds {
                episodes[episodes.count - 1].append(iv)
            } else {
                episodes.append([iv])
            }
            lastEnd = max(lastEnd ?? iv.end, iv.end)
        }
        return episodes.compactMap { episode in
            guard episodeSeconds(episode, floorSeconds: floorSeconds) > 0,
                  let start = episode.first?.start,
                  let end = episode.map(\.end).max() else { return nil }
            return DateInterval(start: start, end: end)
        }
    }

    /// One episode's contribution: union its (already start-sorted) intervals so
    /// overlaps count once, then keep the total only if it reaches the floor.
    nonisolated private static func episodeSeconds(_ episode: [(start: Date, end: Date)], floorSeconds: TimeInterval) -> TimeInterval {
        guard !episode.isEmpty else { return 0 }
        var merged: [(start: Date, end: Date)] = []
        for iv in episode {
            if var last = merged.last, iv.start <= last.end {
                last.end = max(last.end, iv.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(iv)
            }
        }
        let dur = merged.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
        return dur >= floorSeconds ? dur : 0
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

    // MARK: - HR-Based Sleep Estimation

    // MARK: - HealthKit Background HR Sleep Estimation

    /// Estimate sleep from Apple Watch background heart rate samples in HealthKit.
    ///
    /// Apple Watch records HR every ~10 minutes even without Sleep Mode enabled.
    /// This method queries those passive HR samples and detects sleep using the same
    /// HR-drop algorithm as `HRSleepEstimator.estimateSleepFromHR`, adapted for sparser data.
    ///
    /// Use case: user wears Apple Watch overnight but doesn't enable Sleep Focus,
    /// so Apple's native sleep tracking writes no sleep samples to HealthKit.
    ///
    /// - Parameters:
    ///   - windowStart: Start of overnight search window
    ///   - windowEnd: End of overnight search window
    /// - Returns: SleepData with estimated boundaries, or nil if insufficient HR data
    func estimateSleepFromHealthKitHR(
        windowStart: Date,
        windowEnd: Date,
        minimumSamples: Int = 12,
        minimumSleepMinutes: Int = 120
    ) async throws -> SleepData? {
        guard access.isAvailable else { return nil }
        guard let smoothed = try await smoothedOvernightHR(
            windowStart: windowStart, windowEnd: windowEnd,
            minimumSamples: minimumSamples, minimumSleepMinutes: minimumSleepMinutes
        ) else { return nil }
        guard let threshold = HRSleepEstimator.hrSleepThreshold(smoothed) else { return nil }
        guard let sleepStart = HRSleepEstimator.plausibleSleepOnset(smoothed, threshold: threshold, windowStart: windowStart),
              let sleepEnd = HRSleepEstimator.sleepWake(smoothed, threshold: threshold)
        else { return nil }
        // Default: 120 min for full-night detection.
        // Extended-sleep callers pass lower thresholds (e.g. 15 min).
        let sleepMinutes = Int(sleepEnd.timeIntervalSince(sleepStart) / 60)
        guard sleepMinutes >= minimumSleepMinutes else {
            debugLog("[HealthKitManager] HealthKit HR sleep estimation: only \(sleepMinutes) min detected, need \(minimumSleepMinutes)+")
            return nil
        }
        return HRSleepEstimator.estimatedSleepData(sleepStart: sleepStart, sleepEnd: sleepEnd, sleepMinutes: sleepMinutes)
    }

    /// Fetch the passive Watch HR samples for the window and smooth them with a
    /// 20-minute rolling average to handle sparse, noisy data.
    ///
    /// Default: 12 samples (~2 hours at 10-min intervals) for full-night
    /// detection. Extended-sleep callers pass lower thresholds (e.g. 4 samples
    /// for ~40 min), and correspondingly need fewer smoothed points.
    ///
    /// Nil when there are too few samples or Health answers with none
    /// (`TrainingHealthQueries.answersAsNone`); a read that failed or timed
    /// out throws, so the night is not taken to have no Watch heart rate.
    private func smoothedOvernightHR(
        windowStart: Date,
        windowEnd: Date,
        minimumSamples: Int,
        minimumSleepMinutes: Int
    ) async throws -> [(date: Date, hr: Double)]? {
        guard let samples = try await overnightHeartRate(from: windowStart, to: windowEnd) else { return nil }
        guard samples.count >= minimumSamples else {
            debugLog("[HealthKitManager] HealthKit HR sleep estimation: only \(samples.count) samples, need \(minimumSamples)+")
            return nil
        }
        let smoothed = HRSleepEstimator.smoothHRSamples(samples, windowMinutes: 20)
        let minSmoothed = minimumSleepMinutes < 120 ? 3 : 6
        guard smoothed.count >= minSmoothed else { return nil }
        return smoothed
    }

    /// The window's Watch heart rate; nil when Health answers with none.
    private func overnightHeartRate(from windowStart: Date, to windowEnd: Date) async throws -> [(date: Date, hr: Double)]? {
        do {
            return try await heartRate.overnightHeartRateSamples(from: windowStart, to: windowEnd)
        } catch {
            debugLog("[HealthKitManager] HealthKit HR sleep estimation could not read samples: \(error)")
            guard TrainingHealthQueries.answersAsNone(error) else { throw error }
            return nil
        }
    }

}

// MARK: - File-scope helpers
//
// Each names no member of `HealthKitManager` and calls nothing on it, so none needs
// to be inside the type.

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
