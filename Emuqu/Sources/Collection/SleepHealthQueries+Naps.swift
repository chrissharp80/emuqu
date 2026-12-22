// Daytime naps from Apple Health: the nap read, the asleep intervals it
// keeps, and which episodes count as a qualifying nap.

import Foundation
import HealthKit

extension SleepHealthQueries {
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
}
