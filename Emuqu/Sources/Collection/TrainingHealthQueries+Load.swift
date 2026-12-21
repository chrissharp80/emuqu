import Foundation
import HealthKit

// MARK: - Training load: ATL/CTL/TSB and the weekly load

extension TrainingHealthQueries {
    /// Calculate TrainingPeaks-style ATL/CTL/TSB using exponentially weighted moving averages
    /// - ATL: 7-day time constant (acute training load / "fatigue")
    /// - CTL: 42-day time constant (chronic training load / "fitness")
    /// - TSB: CTL - ATL ("form" or freshness)
    /// - restingHR / userMaxHR: the anchors HR-only workouts are scored
    ///   against. Nil resolves them the one way every training-load path does
    ///   (`trainingHeartRateAnchors`: Apple's resting HR, else the user's
    ///   setting; the user's max HR).
    /// - forMorningReading: If true, calculates through YESTERDAY (morning readings reflect overnight recovery)
    func calculateTrainingMetrics(
        restingHR: Double? = nil,
        userMaxHR: Double? = nil,
        forMorningReading: Bool = true,
        relativeTo referenceDate: Date = Date(),
        additionalWorkouts: [HealthKitManager.WorkoutSummary] = [],
        preloadedHealthKitWorkouts: [HealthKitManager.WorkoutSummary]? = nil
    ) async -> HealthKitManager.TrainingMetrics {
        var metrics = await loadMetrics(
            restingHR: restingHR, userMaxHR: userMaxHR, forMorningReading: forMorningReading,
            relativeTo: referenceDate, additionalWorkouts: additionalWorkouts,
            preloadedHealthKitWorkouts: preloadedHealthKitWorkouts
        )
        Self.apply(await vo2Readings(relativeTo: referenceDate), to: &metrics)
        return metrics
    }

    /// `calculateTrainingMetrics` without VO2max: ATL/CTL/TSB and the daily
    /// load from the merged workouts.
    private func loadMetrics(
        restingHR: Double?,
        userMaxHR: Double?,
        forMorningReading: Bool,
        relativeTo referenceDate: Date,
        additionalWorkouts: [HealthKitManager.WorkoutSummary],
        preloadedHealthKitWorkouts: [HealthKitManager.WorkoutSummary]?
    ) async -> HealthKitManager.TrainingMetrics {
        let anchors = await heartRateAnchors(restingHR: restingHR, maxHR: userMaxHR, relativeTo: referenceDate)
        let allWorkouts = await mergedTrainingWorkouts(
            referenceDate: referenceDate,
            additionalWorkouts: additionalWorkouts,
            preloadedHealthKitWorkouts: preloadedHealthKitWorkouts
        )
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: referenceDate)
        let dailyTrimp = Self.buildDailyTrimp(
            workouts: allWorkouts, anchors: anchors, today: today,
            forMorningReading: forMorningReading, calendar: calendar
        )
        return Self.metrics(
            dailyTrimp: dailyTrimp, allWorkouts: allWorkouts, today: today,
            calendar: calendar, forMorningReading: forMorningReading
        )
    }

    /// The heart-rate anchors training load scores HR-only workouts against:
    /// Apple's measured resting HR as of `referenceDate` when Health has one,
    /// else the user's resting-HR setting, and the user's max HR. The live
    /// metrics and the cache's day-by-day series both resolve them here.
    func trainingHeartRateAnchors(relativeTo referenceDate: Date = Date()) async -> TrainingLoadSeries.HeartRateAnchors {
        resolvedAnchors(appleRestingHR: await appleRestingHRForAnchors(relativeTo: referenceDate))
    }

    /// Apple's resting HR as of `referenceDate` for the anchors. A read Apple
    /// Health did not answer is not "no value": the resting HR the load is
    /// already scored against stands (`WorkoutLoadRestingHR.anchors`: the
    /// last Apple value read, else the setting), so a locked store does not
    /// re-anchor every HR-only workout to the setting and have that kept.
    private func appleRestingHRForAnchors(relativeTo referenceDate: Date) async -> Double? {
        let read: Result<Double?, any Error>
        do {
            read = .success(try await answeredAppleRestingHR(relativeTo: referenceDate))
        } catch {
            read = .failure(error)
        }
        return Self.restingHRForAnchors(after: read, standing: { WorkoutLoadRestingHR.anchors.restingHR })
    }

    /// The resting HR the anchors take after Apple's read: the value it
    /// answered, none when it answered with none (the setting then stands
    /// in), and `standing` when it did not answer.
    nonisolated static func restingHRForAnchors(
        after read: Result<Double?, any Error>, standing: () -> Double
    ) -> Double? {
        switch read {
        case let .success(value):
            return value
        case let .failure(error):
            debugLog("[TrainingHealthQueries] Apple resting heart rate read unanswered: \(error.localizedDescription) — the anchors keep the resting HR they had", level: .warning)
            return standing()
        }
    }

    /// The anchors with Apple's resting HR as already read: the user's
    /// resting-HR setting when there is none.
    private func resolvedAnchors(appleRestingHR apple: Double?) -> TrainingLoadSeries.HeartRateAnchors {
        let settings = access.settingsProvider()
        return .resolve(
            appleRestingHR: apple, settingRestingHR: settings.effectiveRestingHR, settingMaxHR: settings.effectiveMaxHR,
            settingLTHR: settings.effectiveLTHR, settingSex: settings.biologicalSex
        )
    }

    /// The caller's anchors, with any it left nil resolved by
    /// `trainingHeartRateAnchors`. LTHR and sex are always the user's
    /// (`effectiveLTHR`, the one the strap's hrTSS divides by).
    private func heartRateAnchors(restingHR: Double?, maxHR: Double?, relativeTo referenceDate: Date) async -> TrainingLoadSeries.HeartRateAnchors {
        let settings = access.settingsProvider()
        let lthr = Double(settings.effectiveLTHR)
        let sex = WorkoutAnalyzer.BanisterSex(settings.biologicalSex)
        if let restingHR, let maxHR { return .init(restingHR: restingHR, maxHR: maxHR, lthr: lthr, sex: sex) }
        let resolved = await trainingHeartRateAnchors(relativeTo: referenceDate)
        return .init(restingHR: restingHR ?? resolved.restingHR, maxHR: maxHR ?? resolved.maxHR, lthr: lthr, sex: sex)
    }

    /// Morning readings stop at yesterday, so today's load is not applied;
    /// the live view takes today as one more EWMA step.
    nonisolated private static func metrics(
        dailyTrimp: [Date: Double],
        allWorkouts: [HealthKitManager.WorkoutSummary],
        today: Date,
        calendar: Calendar,
        forMorningReading: Bool
    ) -> HealthKitManager.TrainingMetrics {
        let todayTrimp = dailyTrimp[today] ?? 0
        let lastDay = forMorningReading ? (calendar.date(byAdding: .day, value: -1, to: today) ?? today) : today
        let load = TrainingLoadSeries.point(through: lastDay, in: dailyTrimp)
        return HealthKitManager.TrainingMetrics(
            atl: load.atl, ctl: load.ctl, tsb: load.tsb,
            dailyTrimp: dailyTrimp, todayTrimp: todayTrimp,
            todayWorkouts: allWorkouts.filter { calendar.isDate($0.date, inSameDayAs: today) },
            recentWorkouts: recentWorkouts(allWorkouts, today: today, calendar: calendar)
        )
    }

    /// The workouts the live metrics are built from: the last
    /// `ewmaLookbackDays` of HealthKit workouts (or the caller's preloaded
    /// list, which may reach further back; `buildDailyTrimp` drops anything
    /// older than its window) merged with the app's own archive.
    ///
    /// `additionalWorkouts` lets the caller fold in explicit extras. The
    /// archive merge happens here rather than in `TrainingMetricsCache` so
    /// every caller gets it: the repair path
    /// (`calculateTrainingLoad → calculateTrainingMetrics`), session
    /// acceptance and reanalysis would otherwise see HealthKit only and
    /// freeze ATL=CTL=0 into the snapshot when HealthKit is empty.
    ///
    /// `fromAppArchive` does not require the main actor (see its
    /// doc-comment) and runs in a detached task: this type is main-actor
    /// isolated, and the 100+ lightweight decodes on main produce a 20 s
    /// tap-to-Start hang.
    ///
    /// Archive (H10) is authoritative; HealthKit only fills in training the app
    /// didn't record — see `mergeArchiveAuthoritative`.
    private func mergedTrainingWorkouts(
        referenceDate: Date,
        additionalWorkouts: [HealthKitManager.WorkoutSummary],
        preloadedHealthKitWorkouts: [HealthKitManager.WorkoutSummary]?
    ) async -> [HealthKitManager.WorkoutSummary] {
        let healthKitWorkouts: [HealthKitManager.WorkoutSummary]
        if let preloaded = preloadedHealthKitWorkouts {
            healthKitWorkouts = preloaded
        } else {
            healthKitWorkouts = await fetchWorkoutsExtended(days: Self.ewmaLookbackDays, relativeTo: referenceDate)
        }
        let archive = self.archive()
        let ftp = TrainingLoadPrecedence.FTPAnchors.current(access.settingsProvider())
        let archiveWorkouts = await Task.detached(priority: .userInitiated) {
            HealthKitManager.WorkoutSummary.fromAppArchive(archive: archive, days: Self.ewmaLookbackDays, relativeTo: referenceDate, ftp: ftp)
        }.value
        return Self.mergeArchiveAuthoritative(
            archive: archiveWorkouts,
            healthKit: healthKitWorkouts,
            additional: additionalWorkouts
        )
    }

    /// The last `days` calendar days of training, today included: every
    /// archive workout plus the HealthKit ones that don't overlap it
    /// (`mergeArchiveAuthoritative`). `healthKitWorkouts` are the caller's
    /// fetch of the same days (`fetchRecentWorkouts`). Both reach back to the
    /// start of the day `days` days ago, one day more than that, so the merge
    /// is trimmed to the window the weekly load score is normalised over.
    private func recentMergedWorkouts(
        days: Int, relativeTo referenceDate: Date, healthKitWorkouts: [HealthKitManager.WorkoutSummary]
    ) async -> [HealthKitManager.WorkoutSummary] {
        let archive = self.archive()
        let ftp = TrainingLoadPrecedence.FTPAnchors.current(access.settingsProvider())
        let archiveWorkouts = await Task.detached(priority: .userInitiated) {
            HealthKitManager.WorkoutSummary.fromAppArchive(archive: archive, days: days, relativeTo: referenceDate, ftp: ftp)
        }.value
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: referenceDate)
        let firstDay = calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
        return Self.mergeArchiveAuthoritative(archive: archiveWorkouts, healthKit: healthKitWorkouts).filter { $0.date >= firstDay }
    }

    /// `Calendar.date` returns optional; falls back to `today` so
    /// the recent-workouts filter degrades to "none" rather than crashing on
    /// the rare invalid-component case.
    nonisolated private static func recentWorkouts(_ all: [HealthKitManager.WorkoutSummary], today: Date, calendar: Calendar) -> [HealthKitManager.WorkoutSummary] {
        let fourteenDaysAgo = calendar.date(byAdding: .day, value: -14, to: today) ?? today
        return all.filter { $0.date >= fourteenDaysAgo }.sorted { $0.date > $1.date }
    }

    /// HealthKit's VO2max as of a date: the newest value and its 30-day
    /// trend, each nil when Health has none.
    struct VO2Readings: Sendable {
        let latest: Double?
        let trend: VO2Trend?
    }

    /// The VO2max readings as of `referenceDate`, each read that Apple Health
    /// did not answer taken as none (logged). Read as of `referenceDate`, so a
    /// reanalysis of a past day stores that day's VO2max, not today's.
    private func vo2Readings(relativeTo referenceDate: Date) async -> VO2Readings {
        VO2Readings(
            latest: await Self.noneIfUnanswered("VO2max") { try await answeredVO2Max(relativeTo: referenceDate) },
            trend: await Self.noneIfUnanswered("VO2max trend") { try await answeredVO2MaxTrend(relativeTo: referenceDate) }
        )
    }

    /// Fold the latest VO2max + 30-day trend into the metrics
    /// snapshot so the sync `TrainingMetricsCache.snapshot()` path makes them
    /// visible to the AI tool layer without an async hop. Both stay nil when no
    /// HealthKit data exists.
    nonisolated private static func apply(_ vo2: VO2Readings, to metrics: inout HealthKitManager.TrainingMetrics) {
        metrics.vo2MaxLatest = vo2.latest
        guard let trend = vo2.trend else { return }
        metrics.vo2MaxChange30Days = trend.latest - trend.oldestInWindow
        metrics.vo2MaxSampleCount30Days = trend.sampleCount
    }

    /// Daily load over the EWMA lookback window, through today
    /// (`TrainingLoadSeries.dailyLoad`, the builder the cache's series uses
    /// too). The window's oldest day is `ewmaLookbackDays` before the last
    /// EWMA day (yesterday for a morning reading, else today). Today is
    /// always bucketed, so a morning reading still reports today's load
    /// without stepping the EWMA with it.
    nonisolated private static func buildDailyTrimp(
        workouts: [HealthKitManager.WorkoutSummary], anchors: TrainingLoadSeries.HeartRateAnchors,
        today: Date, forMorningReading: Bool, calendar: Calendar
    ) -> [Date: Double] {
        let ewmaEndDate = forMorningReading
            ? (calendar.date(byAdding: .day, value: -1, to: today) ?? today)
            : today
        let earliestBucket = calendar.date(byAdding: .day, value: -(ewmaLookbackDays - 1), to: ewmaEndDate) ?? ewmaEndDate
        let daily = TrainingLoadSeries.dailyLoad(
            workouts: workouts, firstDay: earliestBucket, lastDay: today, anchors: anchors, calendar: calendar
        )
        logLoadSources(workouts, from: earliestBucket, through: today, calendar: calendar)
        return daily
    }

    /// One line per build saying how many workouts were scored by power and
    /// how many by heart rate, so a log shows which path the load took.
    nonisolated private static func logLoadSources(
        _ workouts: [HealthKitManager.WorkoutSummary], from first: Date, through last: Date, calendar: Calendar
    ) {
        let inWindow = workouts.filter { (first ... last).contains(calendar.startOfDay(for: $0.date)) }
        guard !inWindow.isEmpty else { return }
        let powerBacked = inWindow.filter { $0.precomputedLoadSource == "power" }.count
        debugLog("[HealthKitManager.TrainingLoad] dailyTRIMP built from \(inWindow.count) workouts — \(powerBacked) power-backed, \(inWindow.count - powerBacked) other")
    }

    /// Lookback window for the live EWMA chain. 180 days ≈ 4.3× the 42-day
    /// CTL time constant, so the zero seed leaves e^(−180/42) ≈ 1.4 % of
    /// the CTL of 180 days ago in today's CTL — no "seed from average"
    /// (that biased CTL toward the older, lower-volume tail).
    nonisolated static let ewmaLookbackDays = 180

    /// Calculate comprehensive training load
    /// - forMorningReading: If true, calculates through yesterday (for stored morning HRV context)
    ///                      If false, includes today's training (for live current-state display)
    ///
    /// The recent workouts, weekly load and days since a hard workout come
    /// from the same archive-authoritative merge as the ATL/CTL metrics, so a
    /// strap workout that never reached HealthKit counts in all of them, and
    /// all of them use the same resolved heart-rate anchors.
    ///
    /// Apple's resting heart rate and VO2max are read once (`LoadReadings`);
    /// a read Apple Health did not answer counts as none here.
    func calculateTrainingLoad(days: Int = 7, forMorningReading: Bool = true, relativeTo referenceDate: Date = Date()) async -> HealthKitManager.TrainingLoad {
        let recent = await fetchRecentWorkouts(days: days, relativeTo: referenceDate)
        return await trainingLoad(
            days: days, forMorningReading: forMorningReading, relativeTo: referenceDate,
            recentHealthKit: recent, extendedHealthKit: nil, readings: await loadReadings(relativeTo: referenceDate)
        )
    }

    /// `calculateTrainingLoad`, but nil when HealthKit did not answer a
    /// workout query (`queryWorkouts`: the store locked, an error, a
    /// timeout). A caller that keeps a snapshot from the result must not take
    /// a query that failed for a period with no workouts: the load would read
    /// low, from the archive's workouts alone. ATL/CTL/TSB do not depend on
    /// Apple's resting heart rate or VO2max, so an unanswered read of those
    /// leaves only that field missing (`loadReadings`), as for a value Health
    /// does not have yet.
    func answeredTrainingLoad(
        days: Int = 7, forMorningReading: Bool = true, relativeTo referenceDate: Date
    ) async -> HealthKitManager.TrainingLoad? {
        guard let recent = await queryWorkouts(days: days, relativeTo: referenceDate),
              let extended = await queryWorkouts(days: Self.ewmaLookbackDays, relativeTo: referenceDate) else {
            debugLog("[TrainingHealthQueries] Health did not answer the workout query for \(referenceDate); no load built", level: .warning)
            return nil
        }
        return await trainingLoad(
            days: days, forMorningReading: forMorningReading, relativeTo: referenceDate,
            recentHealthKit: recent, extendedHealthKit: extended, readings: await loadReadings(relativeTo: referenceDate)
        )
    }

    /// Apple's resting heart rate (the anchor HR-only workouts are scored
    /// against) and VO2max, as read for one training load.
    struct LoadReadings: Sendable {
        let appleRestingHR: Double?
        let vo2: VO2Readings
    }

    /// The readings. Resting heart rate is read as of now, as the load's
    /// anchors are: with none they fall back to the user's resting-HR
    /// setting, and a read Apple Health did not answer keeps the resting HR
    /// they had (`appleRestingHRForAnchors`). A VO2max read it did not
    /// answer is taken as none (logged).
    private func loadReadings(relativeTo referenceDate: Date) async -> LoadReadings {
        LoadReadings(appleRestingHR: await appleRestingHRForAnchors(relativeTo: Date()), vo2: await vo2Readings(relativeTo: referenceDate))
    }

    /// The load built from HealthKit workouts already fetched: `recentHealthKit`
    /// for the last `days` days, and `extendedHealthKit` for the EWMA chain
    /// (nil fetches it, reading a failed query as none), with Apple's resting
    /// heart rate and VO2max as already read.
    private func trainingLoad(
        days: Int, forMorningReading: Bool, relativeTo referenceDate: Date,
        recentHealthKit: [HealthKitManager.WorkoutSummary], extendedHealthKit: [HealthKitManager.WorkoutSummary]?,
        readings: LoadReadings
    ) async -> HealthKitManager.TrainingLoad {
        let workouts = await recentMergedWorkouts(days: days, relativeTo: referenceDate, healthKitWorkouts: recentHealthKit)
        let anchors = resolvedAnchors(appleRestingHR: readings.appleRestingHR)
        var metrics = await loadMetrics(
            restingHR: anchors.restingHR, userMaxHR: anchors.maxHR,
            forMorningReading: forMorningReading, relativeTo: referenceDate,
            additionalWorkouts: [], preloadedHealthKitWorkouts: extendedHealthKit
        )
        Self.apply(readings.vo2, to: &metrics)
        var load = Self.trainingLoad(
            workouts: workouts, days: days, anchors: anchors, vo2Max: metrics.vo2MaxLatest,
            metrics: metrics, relativeTo: referenceDate
        )
        load.vo2MaxChange30Days = metrics.vo2MaxChange30Days
        load.vo2MaxSampleCount30Days = metrics.vo2MaxSampleCount30Days
        return load
    }

    /// The training load from already-fetched parts. Weekly load score: the
    /// sum of intensity scores, normalised to 7 days, capped at 100. Intensity
    /// and "hard" are both judged against `anchors`.
    static func trainingLoad(
        workouts: [HealthKitManager.WorkoutSummary],
        days: Int,
        anchors: TrainingLoadSeries.HeartRateAnchors,
        vo2Max: Double?,
        metrics: HealthKitManager.TrainingMetrics,
        relativeTo referenceDate: Date
    ) -> HealthKitManager.TrainingLoad {
        let intensity = workouts.reduce(0) { $0 + $1.intensityScore(anchors: anchors) }
        return HealthKitManager.TrainingLoad(
            vo2Max: vo2Max,
            recentWorkouts: workouts,
            weeklyLoadScore: min(intensity / Double(max(days, 1)) * 7, 100),
            daysSinceHardWorkout: HealthKitManager.TrainingLoad.daysSinceHardWorkout(
                in: workouts, anchors: anchors, relativeTo: referenceDate
            ),
            acuteChronicRatio: metrics.acuteChronicRatio,
            metrics: metrics
        )
    }
}
