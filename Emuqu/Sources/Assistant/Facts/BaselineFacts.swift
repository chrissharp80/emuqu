// The baseline.* namespace.

import CoreLocation
import CoreMotion
import Foundation
import os

// MARK: - baseline.* namespace
//
// Trailing 7-day and 30-day personal baselines for "how am I trending"
// questions, read from the archive's overnight sessions. Neither is the
// recovery score's baseline, which is the ln-mean of up to the 60 most
// recent usable nights before the scored one
// (`BaselineTracker.recoveryBaselineStats`).
//
// Like the tracker, it skips readings unreliable for HRV aggregates and
// counts one reading per night (`SleepSchedule.nightKey`). Where a night
// has two readings it takes the one that ends latest, the morning end of
// the night; the tracker's finer tie-break on window quality uses fields
// the archive index does not hold.

struct BaselineNamespace: FactNamespaceResolver {
    let namespace = "baseline"
    let services: FactServices
    let archive: SessionArchive

    struct Sample {
        let date: Date
        /// The morning the night belongs to (`SessionDay`).
        let day: Date
        let rmssd: Double
        let hr: Double
    }

    /// The latest overnight session in `all`, only if it is last night's:
    /// its wake day is today, the rule `DeterministicIntent.todaysOvernightEntry`
    /// and the prompt's `recovery_score_today` use. An age limit is not that
    /// rule: a night begun 23:00 two evenings ago is 33 hours old at 08:00,
    /// so after a skipped night yesterday morning's deviation would be
    /// presented as today's.
    nonisolated static func lastNight(in all: [Sample], now: Date, calendar: Calendar = .current) -> Sample? {
        guard let latest = all.last, calendar.isDate(latest.day, inSameDayAs: now) else { return nil }
        return latest
    }

    /// One overnight session per night, with analysis results, sorted oldest → newest.
    /// Excludes untrustworthy-HRV readings so the AI's rolling
    /// RMSSD baseline matches the app's `BaselineTracker` (which does too).
    /// Each resolver reads this once and derives everything else from it.
    private func samples() -> [Sample] {
        let schedule = services.settingsManager.settingsSnapshot.sleepSchedule
        let usable = archive.store.entries.filter { $0.sessionType == .overnight && $0.isReliableForHRVAggregates }
        return Self.onePerNight(usable, schedule: schedule)
            .sorted { $0.date < $1.date }
            .compactMap { sample(for: $0) }
    }

    /// One entry per night (`SleepSchedule.groupedByNight`): the one that
    /// ends latest, so a night recorded twice counts once in every mean, as
    /// in `usableNightCount`.
    static func onePerNight(_ entries: [SessionArchiveEntry], schedule: SleepSchedule) -> [SessionArchiveEntry] {
        schedule.groupedByNight(entries) { $0.date }
            .compactMap { night in night.max { ($0.endDate ?? $0.date) < ($1.endDate ?? $1.date) } }
    }

    /// From the index's mirror of the session's RMSSD and mean HR (written
    /// from the same analysis result) when it carries both, so no session
    /// file is read; else from the session file.
    private func sample(for entry: SessionArchiveEntry) -> Sample? {
        if let rmssd = entry.meanRMSSD, let hr = entry.meanHR {
            return rmssd > 0 ? Sample(date: entry.date, day: SessionDay.date(of: entry), rmssd: rmssd, hr: hr) : nil
        }
        guard let session = archive.retrieveLightweightOrLog(entry.sessionId),
              let td = session.analysisResult?.timeDomain,
              td.rmssd > 0
        else { return nil }
        return Sample(date: session.startDate, day: SessionDay.date(of: session), rmssd: td.rmssd, hr: td.meanHR)
    }

    /// The samples within the `days` days before `now` (7 matches
    /// BaselineTracker's `baselineWindowDays`, its short display window).
    private static func window(_ all: [Sample], days: Int, now: Date) -> [Sample] {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) else {
            return []
        }
        return all.filter { $0.date >= cutoff }
    }

    /// Last night's RMSSD as a % deviation from the geometric mean of the
    /// earlier sessions within `days`.
    private func rmssdDeviationPct(days: Int) -> FactValue {
        let all = samples()
        let now = services.now
        guard let today = Self.lastNight(in: all, now: now) else {
            return .missing(reason: .notRecorded, detail: "no overnight session from last night")
        }
        let prior = Self.window(all, days: days, now: now).filter { $0.date < today.date }.map(\.rmssd)
        guard let baseline = Self.geometricMean(prior), baseline > 0 else {
            return .missing(reason: .notYetComputed, detail: "no prior \(days)-day data to compare against")
        }
        return .double(((today.rmssd - baseline) / baseline) * 100.0)
    }

    /// Geometric mean of RMSSD over the trailing `days`.
    private func rmssdMean(days: Int) -> FactValue {
        guard let gm = Self.geometricMean(Self.window(samples(), days: days, now: services.now).map(\.rmssd)) else {
            return .missing(reason: .notYetComputed, detail: "fewer than 1 valid overnight session in the last \(days) days")
        }
        return .double(gm)
    }

    /// Arithmetic mean of overnight mean HR over the trailing `days`.
    private func hrMean(days: Int) -> FactValue {
        let recent = Self.window(samples(), days: days, now: services.now).map(\.hr)
        guard !recent.isEmpty else {
            return .missing(reason: .notYetComputed, detail: "fewer than 1 valid overnight session in the last \(days) days")
        }
        return .double(recent.reduce(0, +) / Double(recent.count))
    }

    /// Distinct nights among the usable sessions, grouped the way
    /// `BaselineTracker` holds one point per night
    /// (`SleepSchedule.groupedByNight`), so two recordings of one night count once.
    private func usableNightCount() -> Int {
        let schedule = services.settingsManager.settingsSnapshot.sleepSchedule
        return schedule.groupedByNight(samples()) { $0.date }.count
    }

    /// Geometric mean of a positive series = exp(mean(ln(x))). Falls back
    /// to nil on empty / non-positive input.
    private static func geometricMean(_ xs: [Double]) -> Double? {
        let positives = xs.filter { $0 > 0 }
        guard !positives.isEmpty else { return nil }
        let meanLn = positives.map(log).reduce(0, +) / Double(positives.count)
        return exp(meanLn)
    }

    private func baselineAvailability() -> Availability {
        let entries = archive.store.entries.filter { $0.sessionType == .overnight }
        guard !entries.isEmpty,
              let earliest = entries.map(\.date).min(),
              let latest = entries.map(\.date).max()
        else { return .unavailable }
        return Availability(hasData: true, validRange: earliest ... latest, lastUpdated: latest)
    }

    var entries: [FactEntry] {
        return [
            baselineRmssdMean7dEntry,
            baselineRmssdDeviationPctTodayEntry,
            baselineHrMean7dEntry,
            // 30-day baseline variants. The 7-day surface above is the
            // short-term view (the recovery score itself uses its own ln-mean
            // baseline, not this figure); the 30-day surface is
            // for "is my fitness trending up over the month?" questions
            // (Whoop / Garmin both expose this prominently).
            baselineRmssdMean30dEntry,
            baselineRmssdDeviationPctTodayVs30dEntry,
            baselineHrMean30dEntry,
            baselineHrDeviationPctTodayVs30dEntry,
            baselineDaysOfHistoryEntry,
            baselineIsEstablishedEntry
        ]
    }

    private var baselineRmssdMean7dEntry: FactEntry {
        .fixed(
            key: "baseline.rmssd.mean_7d",
            description: "Geometric mean of RMSSD across the trailing 7 days of overnight sessions. ms.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.rmssdMean(days: 7) }
        )
    }

    private var baselineRmssdDeviationPctTodayEntry: FactEntry {
        .fixed(
            key: "baseline.rmssd.deviation_pct_today",
            description: "Today's latest session RMSSD as a percentage deviation from the 7-day geometric mean baseline. Positive = above baseline. %.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.rmssdDeviationPct(days: 7) }
        )
    }

    private var baselineHrMean7dEntry: FactEntry {
        .fixed(
            key: "baseline.hr.mean_7d",
            description: "Mean overnight heart rate (each session's analysis-window mean) across the trailing 7 days. bpm. Not Apple's resting HR — don't compare the two.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.hrMean(days: 7) }
        )
    }

    private var baselineRmssdMean30dEntry: FactEntry {
        .fixed(
            key: "baseline.rmssd.mean_30d",
            description: "Geometric mean of RMSSD across the trailing 30 days of overnight sessions. ms.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.rmssdMean(days: 30) }
        )
    }

    private var baselineRmssdDeviationPctTodayVs30dEntry: FactEntry {
        .fixed(
            key: "baseline.rmssd.deviation_pct_today_vs_30d",
            description: "Today's latest session RMSSD as a percentage deviation from the 30-day geometric mean baseline. Positive = above the long-term baseline. %.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.rmssdDeviationPct(days: 30) }
        )
    }

    private var baselineHrMean30dEntry: FactEntry {
        .fixed(
            key: "baseline.hr.mean_30d",
            description: "Mean overnight heart rate (each session's analysis-window mean) across the trailing 30 days. bpm. Use to answer 'has my overnight HR drifted up?'. Not Apple's resting HR — don't compare the two.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.hrMean(days: 30) }
        )
    }

    private var baselineHrDeviationPctTodayVs30dEntry: FactEntry {
        .fixed(
            key: "baseline.hr.deviation_pct_today_vs_30d",
            description: "Last night's overnight mean HR as a percentage deviation from the prior 30-day overnight mean. Positive = elevated (often seen with stress, fatigue or a hard training block). %.",
            valueType: "Double",
            availability: { self.baselineAvailability() },
            resolve: { self.hrDeviationPctTodayVs30d() }
        )
    }

    /// Last night's mean HR against the mean of the 30 days before it, in percent.
    private func hrDeviationPctTodayVs30d() -> FactValue {
        let all = samples()
        let now = services.now
        guard let today = Self.lastNight(in: all, now: now) else {
            return .missing(reason: .notRecorded, detail: "no overnight session from last night")
        }
        let prior = Self.window(all, days: 30, now: now).filter { $0.date < today.date }.map(\.hr)
        guard !prior.isEmpty else {
            return .missing(reason: .notYetComputed, detail: "no prior 30-day data to compare against")
        }
        let baseline = prior.reduce(0, +) / Double(prior.count)
        guard baseline > 0 else { return .missing(reason: .notYetComputed) }
        return .double(((today.hr - baseline) / baseline) * 100.0)
    }

    private var baselineDaysOfHistoryEntry: FactEntry {
        .fixed(
            key: "baseline.days_of_history",
            description: """
            Number of nights with a usable overnight reading, up to the 60 most recent the recovery score's baseline reads, whatever their age (one per night however many recordings it has; readings with untrustworthy HRV \
            excluded). Counted from the session archive the way the score's baseline keys nights, so it can differ from the score's own count when a night was recorded but never added to the baseline.
            """,
            valueType: "Int",
            availability: { self.baselineAvailability() },
            resolve: {
                .integer(min(self.usableNightCount(), 60))
            }
        )
    }

    private var baselineIsEstablishedEntry: FactEntry {
        .fixed(
            key: "baseline.is_established",
            description: """
            Whether the personal baseline is established, by the app's rule: usable overnight readings on at least 3 different nights. A night is scored against the nights before it, so the first score that uses the baseline is the 4th night's; \
            the first 3 nights use general RMSSD bands. Confidence keeps \
            growing until about 7 nights. Counted from the session archive like baseline.days_of_history, so in rare cases it can say true a night before the score's own baseline does.
            """,
            valueType: "Bool",
            availability: { self.baselineAvailability() },
            resolve: {
                .boolean(self.usableNightCount() >= BaselineTracker.RecoveryBaselineStats.minimumDays)
            }
        )
    }
}
