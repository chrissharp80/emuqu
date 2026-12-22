import Foundation

/// Builds an `AssistantContext` from the live app state on every request.
///
/// **No caching.** Prior iterations kept a 5-minute cache and — even at 60 s —
/// users would change something (max HR, finish a workout, delete a session)
/// and then have to wait or resend for the AI to notice. "Always fresh" is
/// the contract now: whatever's on disk + in memory the moment the user
/// presses Send is what the AI sees.
///
/// Build is still run on a dedicated background queue so it never blocks the
/// caller's thread. Sub-component caches still exist where they're a real
/// win — `AnalysisSummaryCache` memoises the expensive per-session summary
/// generation so the top-level rebuild isn't pulling that work each time.
///
/// Reads sessions from `SessionArchive`, settings from `SettingsManager`,
/// runs `TrendAnalyzer`. Pulls per-session sleep/training/vitals from the
/// session's frozen snapshots — never re-queries HealthKit, so it's fast
/// and won't trigger permission prompts.
final class AssistantContextSource: Sendable {
    private let queue = DispatchQueue(label: "com.chrissharp.flowrecovery.assistant.contextsource", qos: .userInitiated)
    /// The services the context is built from.
    let services: ContextServices

    init(services: ContextServices) {
        self.services = services
    }

    // MARK: - Public

    /// Returns a freshly built context. Always runs the build on a
    /// background queue — never blocks the caller's thread. Safe to call
    /// from `@MainActor` without freezing the UI.
    ///
    /// The canonical live training-load snapshot resolves on
    /// MainActor BEFORE `build()` goes to a background queue. Calling
    /// `MainActor.assumeIsolated { TrainingLoadRegistry.live(from: trainingMetricsCache) }` inside the
    /// downstream AnalysisSummaryGenerator's cumulative-load gate instead
    /// traps when invoked off-main (the queue.async closure
    /// runs on a serial bg queue). Capturing here and threading through is the
    /// structural equivalent of `HolisticDailyReport.liveLoadSnapshot`.
    ///
    /// The live-workout / live-HRV overlay after the build is belt-and-braces:
    /// `build()` populates both via ContextBuilder, but doing it again here
    /// makes the snapshot (and the workout's samples, kept with it) reflect
    /// the state at the exact moment we return rather than the instant the
    /// build started. (The workout broker returns
    /// nil once its snapshot is more than 12 s old, and both brokers return
    /// nil when nothing is recording.)
    ///
    /// The `BaselineTracker` is fetched on MainActor for the same reason (it
    /// hangs off the MainActor `RRCollector`); the tracker itself is
    /// lock-protected and safe to read from the build queue.
    ///
    /// The context is for a provider with `sharing`, and is built from inputs
    /// shaped for it (`HealthDataShaping`, `LiveWorkoutFeed`): every derived
    /// line (the analysis summary, causes and findings, trends, the rendered
    /// live state) is computed without what that provider may not be given.
    /// Apple on-device and a provider that does not train on its input get
    /// `.allData`.
    func currentContext(sharing: HealthDataSharing) async -> AssistantContext {
        let (liveLoadSnapshot, liveMetrics, tracker) = await MainActor.run {
            (
                TrainingLoadRegistry.live(from: self.services.trainingMetricsCache),
                HealthDataShaping.trainingMetrics(self.services.trainingMetricsCache.current, sharing: sharing),
                self.services.collectorBox.collector?.baselineTracker
            )
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                var context = self.build(sharing: sharing, liveLoadSnapshot: liveLoadSnapshot, liveMetrics: liveMetrics, baselineTracker: tracker)
                let feed = self.services.liveWorkoutFeed(sharing: sharing)
                context.liveWorkout = feed.snapshot()
                context.liveWorkoutSamples = context.liveWorkout == nil ? nil : feed.samples()
                context.liveHRVSession = self.services.liveHRVBroker.currentSnapshot()
                continuation.resume(returning: context)
            }
        }
    }

    /// Builds the whole-data context so the summary cache is warm before the
    /// first send; nothing is returned or sent.
    func warmContext() async {
        _ = await currentContext(sharing: .allData)
    }

    // MARK: - Build

    /// Sleep + training read straight from the session's frozen snapshots, and
    /// TrendAnalyzer ignores non-overnight sessions internally. Each night's
    /// summary is generated against the baseline that night was scored with
    /// (the nights before it), as Morning Results does, so Flo's title and
    /// causes cannot contradict the screen. The "today" anchor is the night
    /// the dashboard headlines (`anchorSessions`), falling back to the most
    /// recent session of any type.
    ///
    /// The live load is marked with the "today" night, so Flo's score advice
    /// holds back "go hard" when the Dashboard says "let it absorb".
    private func build(
        sharing: HealthDataSharing,
        liveLoadSnapshot: TrainingLoadRegistry.TrainingLoad?,
        liveMetrics: TrainingMetrics?,
        baselineTracker: BaselineTracker?
    ) -> AssistantContext {
        let settings = HealthDataShaping.settings(services.settingsManager.settingsSnapshot, sharing: sharing)
        let (recentSessions, unreadable) = recentLightweightSessions(sharing: sharing)
        let (latestSession, yesterdaySession) = Self.anchorSessions(in: recentSessions, calendar: .current)
        var liveLoadSnapshot = liveLoadSnapshot
        if let latestSession, latestSession.sessionType == .overnight { liveLoadSnapshot?.mark(latestSession, metrics: liveMetrics) }
        let scoringBaseline = { (session: HRVSession?) in
            session.flatMap { baselineTracker?.recoveryBaselineStats(excludingNightOf: $0, sleepSchedule: settings.sleepSchedule) }
        }
        return noting(unreadable, in: ContextBuilder.build(
            services: services, sharing: sharing, latestSession: latestSession, yesterdaySession: yesterdaySession, recentSessions: recentSessions,
            sleepInput: AnalysisSleepInput(from: latestSession?.sleepSnapshot),
            sleepTrend: .recentNights(before: latestSession, in: recentSessions),
            trainingContext: latestSession?.trainingSnapshot,
            userSettings: settings, customTagNames: settings.customTags.map(\.name),
            baseline: baselineTracker?.baseline,
            baselineStats: scoringBaseline(latestSession), yesterdayBaselineStats: scoringBaseline(yesterdaySession),
            trends7Day: TrendAnalyzer.analyze(sessions: recentSessions, period: .week),
            trends30Day: TrendAnalyzer.analyze(sessions: recentSessions, period: .month),
            liveLoadSnapshot: liveLoadSnapshot
        ))
    }

    private func noting(_ unreadable: Int, in context: AssistantContext) -> AssistantContext {
        var context = context
        context.unreadableRecentSessions = unreadable
        return context
    }

    /// Lightweight sessions (no rrSeries blob) for the last ~30 days, as a
    /// provider with `sharing` may see them (`FactArchive`), newest first,
    /// and how many of them could not be read.
    private func recentLightweightSessions(sharing: HealthDataSharing) -> (sessions: [HRVSession], unreadable: Int) {
        let settingsManager = services.settingsManager
        let archive = FactArchive(services.sessionArchive, sharing: sharing) { settingsManager.settingsSnapshot }
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date.distantPast
        let entries = archive.entries
            .filter { $0.date >= cutoff }
            .sorted { $0.date > $1.date }
        let sessions = entries.compactMap { archive.retrieveLightweightOrLog($0.sessionId, caller: "AssistantContextSource.build") }
        return (sessions, entries.count - sessions.count)
    }

    /// Yesterday = the next overnight session before today's anchor. Skipping
    /// the latest and taking the next means day-over-day questions get a real
    /// comparison rather than the model inventing values.
    /// Today's and the previous night's sessions, picked as the dashboard
    /// picks its headline night (`DashboardSessionPolicy.latestOvernightComplete`):
    /// the latest wake day's longest reliable overnight, so on a night split
    /// by a strap restart the model and the dashboard quote the same half,
    /// and an unreliable partial never anchors "today". The previous night is
    /// the same pick among earlier nights, never the other half of tonight.
    /// With no reliable overnight, today falls back to the most recent
    /// session of any type. `sessions` is newest first.
    static func anchorSessions(in sessions: [HRVSession], calendar: Calendar) -> (latest: HRVSession?, yesterday: HRVSession?) {
        guard let tonight = DashboardSessionPolicy.latestOvernightComplete(in: sessions, calendar: calendar) else {
            return (sessions.first, nil)
        }
        let night = DashboardSessionPolicy.nightDay(of: tonight, calendar: calendar)
        let earlier = sessions.filter { DashboardSessionPolicy.nightDay(of: $0, calendar: calendar) < night }
        return (tonight, DashboardSessionPolicy.latestOvernightComplete(in: earlier, calendar: calendar))
    }
}

// MARK: - Archive change notification

extension Notification.Name {
    /// Posted by `RRCollector.notifyArchiveChanged()` whenever the session
    /// archive mutates. Consumed by the dashboard and trends listeners;
    /// AssistantContextSource does not rely on it.
    static let flowRecoveryArchiveChanged = Notification.Name("FlowRecoveryArchiveChanged")
    /// Posted when a session's underlying data (sleep,
    /// training context) changes meaningfully after the session was
    /// already scored. Listener in RRCollector picks it up and
    /// triggers a reanalyze so the frozen score doesn't stay stuck at
    /// a crash-truncated value. The notification's `object` is the
    /// session UUID; userInfo contains `"reason"` ("sleep" or
    /// "training") and `"detail"` for the log.
    static let flowRecoveryRescoreNeeded = Notification.Name("FlowRecoveryRescoreNeeded")
}
