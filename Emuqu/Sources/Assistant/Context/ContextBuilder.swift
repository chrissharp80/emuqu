import CoreLocation
import Foundation

/// Builds an `AssistantContext` from the live app state.
///
/// The caller (typically `AssistantContextSource`) gathers the sessions,
/// settings, baselines and training load from its data sources and hands them
/// in; the builder never reads the session archive or HealthKit. The few
/// process-wide services it reads come in `services`: the live workout and
/// HRV brokers, the ambient location cache, the body weight in settings
/// (workout calories), and the shared `AnalysisSummaryCache`, which it also
/// writes. A test that needs those fixed builds the `ContextServices` from a
/// container with overrides.
///
/// All inputs except `userSettings` are optional. Missing data degrades
/// gracefully — the resulting context simply omits the corresponding
/// snapshot fields.
///
/// The context is for a provider with `sharing`: the caller hands in
/// sessions, settings and training context already shaped for it
/// (`AssistantContextSource`), the live workout is read through
/// `LiveWorkoutFeed`, and the analysis summaries are cached under that
/// sharing, so a summary written from Apple Health data is never handed to a
/// build without it.
enum ContextBuilder {
    /// The summaries are generated before the context is assembled, so the
    /// lite snapshots of those sessions carry the titles generated here.
    static func build(
        services: ContextServices,
        sharing: HealthDataSharing,
        latestSession: HRVSession?,
        yesterdaySession: HRVSession? = nil,
        recentSessions: [HRVSession],
        sleepInput: AnalysisSleepInput = .empty,
        sleepTrend: AnalysisSleepTrendInput? = nil,
        trainingContext: TrainingContext? = nil,
        userSettings: UserSettings,
        customTagNames: [String] = [],
        baseline: BaselineTracker.Baseline? = nil,
        baselineStats: BaselineTracker.RecoveryBaselineStats? = nil,
        yesterdayBaselineStats: BaselineTracker.RecoveryBaselineStats? = nil,
        trends7Day: TrendAnalyzer.TrendSummary? = nil,
        trends30Day: TrendAnalyzer.TrendSummary? = nil,
        // Pre-resolved on MainActor by the caller so the
        // downstream AnalysisSummaryGenerator doesn't have to hop back
        // via `MainActor.assumeIsolated` (which traps off-main).
        liveLoadSnapshot: TrainingLoadRegistry.TrainingLoad? = nil
    ) -> AssistantContext {
        let (cache, live) = (SharedSummaryCache(cache: services.analysisSummaryCache, sharing: sharing), services.liveWorkoutFeed(sharing: sharing))
        let summary = computeOrFetchSummary(
            cache: cache, session: latestSession, recentSessions: recentSessions, sleepInput: sleepInput, sleepTrend: sleepTrend,
            trainingContext: trainingContext, userSettings: userSettings, liveLoadSnapshot: liveLoadSnapshot, baselineStats: baselineStats)
        let diagnostic = yesterdayDiagnostic(cache: cache, session: yesterdaySession, recentSessions: recentSessions, userSettings: userSettings, baselineStats: yesterdayBaselineStats)
        let titles = summaryTitles([(latestSession, summary), (yesterdaySession, diagnostic)])
        return AssistantContext(
            generatedAt: Date(),
            userProfile: buildUserProfile(settings: userSettings, customTagNames: customTagNames, effectiveVO2Max: effectiveVO2Max(settings: userSettings, training: trainingContext)),
            today: latestSession.flatMap { buildSessionSnapshot(session: $0, trainingFallback: trainingContext, liveLoad: liveLoadSnapshot, temperatureUnit: userSettings.temperatureUnit) },
            yesterday: yesterdaySession.flatMap { buildSessionSnapshot(session: $0, trainingFallback: nil, liveLoad: nil, temperatureUnit: userSettings.temperatureUnit) },
            yesterdayDiagnostic: diagnostic, recent: recentLiteSnapshots(recentSessions, liveLoad: liveLoadSnapshot, titles: titles),
            baselines: buildBaselineSnapshot(baseline: baseline, stats: baselineStats),
            trends7Day: trends7Day.map { buildTrendSnapshot(summary: $0, periodLabel: "7 Days") }, trends30Day: trends30Day.map { buildTrendSnapshot(summary: $0, periodLabel: "30 Days") },
            analysisSummary: summary,
            recentWorkouts: buildWorkoutHistory(sessions: recentSessions, settings: HealthDataShaping.settings(services.settingsManager.settingsSnapshot, sharing: sharing)),
            liveWorkout: live.snapshot(), liveHRVSession: services.liveHRVBroker.currentSnapshot(), ambientLocation: buildAmbientLocationSnapshot(services.ambientLocationService),
            liveWorkoutSamples: liveWorkoutSamples(live)
        )
    }

    /// The live workout's samples, captured only while a workout snapshot is
    /// live so the context's HR history matches its `liveWorkout`.
    private static func liveWorkoutSamples(_ live: LiveWorkoutFeed) -> [WorkoutSample]? {
        live.isRecording ? live.samples() : nil
    }

    /// The shared summary cache as one sharing reads and writes it: every
    /// fingerprint is combined with the sharing, so a summary generated from
    /// Apple Health data never answers a build without it.
    private struct SharedSummaryCache {
        let cache: AnalysisSummaryCache
        let sharing: HealthDataSharing

        /// The cache key: the session's, the summary's other inputs, the
        /// age the night's findings are written with and the sharing.
        func fingerprint(for session: HRVSession, inputs: Int, age: Int?) -> Int {
            var hasher = Hasher()
            hasher.combine(AnalysisSummaryCache.fingerprint(for: session, inputs: inputs))
            hasher.combine(age)
            hasher.combine(sharing)
            return hasher.finalize()
        }
    }

    /// The titles of the summaries generated in this build, by session id.
    private static func summaryTitles(
        _ pairs: [(HRVSession?, AssistantContext.AnalysisSummarySnapshot?)]
    ) -> [UUID: String] {
        var titles: [UUID: String] = [:]
        for case let (session?, summary?) in pairs {
            titles[session.id] = summary.analysisTitle
        }
        return titles
    }

    /// Yesterday's sleep/training data lives on the session itself, and its
    /// sleep trend is the week of nights before it in `recentSessions`. Today's
    /// live training load is not passed: it describes now, not yesterday, so
    /// the generator reads the load frozen on yesterday's session instead.
    /// `baselineStats` is the baseline yesterday's night was scored against.
    private static func yesterdayDiagnostic(
        cache: SharedSummaryCache,
        session: HRVSession?,
        recentSessions: [HRVSession],
        userSettings: UserSettings,
        baselineStats: BaselineTracker.RecoveryBaselineStats?
    ) -> AssistantContext.AnalysisSummarySnapshot? {
        computeOrFetchSummary(
            cache: cache,
            session: session,
            recentSessions: recentSessions,
            sleepInput: AnalysisSleepInput(from: session?.sleepSnapshot),
            sleepTrend: .recentNights(before: session, in: recentSessions),
            trainingContext: session?.trainingSnapshot,
            userSettings: userSettings,
            liveLoadSnapshot: nil,
            baselineStats: baselineStats
        )
    }

    /// Mirrors the scoring path (RRCollector / WorkoutRecorder): a manual
    /// override wins, else the HealthKit estimate (carried on the
    /// already-resolved trainingContext, so no MainActor hop here) when the
    /// user opted in. Without the HealthKit estimate the passive context would
    /// show VO2max only to a user who typed a manual override.
    private static func effectiveVO2Max(settings: UserSettings, training: TrainingContext?) -> Double? {
        if let override = settings.vo2MaxOverride { return override }
        return settings.useHealthKitVO2Max ? training?.vo2Max : nil
    }

    /// Recent sessions in lite form — most recent first, capped at 14.
    /// `titles` holds the summary titles generated in this build.
    private static func recentLiteSnapshots(
        _ sessions: [HRVSession],
        liveLoad: TrainingLoadRegistry.TrainingLoad?,
        titles: [UUID: String]
    ) -> [AssistantContext.SessionSnapshotLite] {
        sessions
            .filter { $0.state == .complete || $0.state == .paused }
            .sorted { $0.startDate > $1.startDate }
            .prefix(14)
            .map { buildLiteSnapshot(session: $0, liveLoad: liveLoad, title: titles[$0.id]) }
    }

    /// Snapshot the always-on resolved-address cache so it
    /// reaches every conversation's system prompt, workout or not. Both
    /// reads go through `AmbientLocationService`'s lock-protected
    /// state — `cachedLocation` for the raw fix, `cachedResolvedAddress`
    /// for the road / locality / cross-street mirror that
    /// `RoadGeocodingService.publishContext` pushes on every resolution.
    /// No MainActor hop, no `DispatchQueue.main.sync` — both readers
    /// are safe from any Swift Concurrency context (Tasks, detached
    /// work, cooperative pool workers).
    ///
    /// Reading `RoadGeocodingService.current`
    /// directly via `MainActor.assumeIsolated { ... }` would
    /// crash (EXC_BREAKPOINT) when the builder runs from a
    /// non-MainActor thread, which is most of the time when
    /// `AssistantContextSource.currentContext(sharing:)` is awaited from a
    /// background Task.
    ///
    /// 600 s on the address mirror — the same generous window as the raw fix.
    /// The resolved address only ages by distance (handled inside
    /// RoadGeocodingService); a 5-minute-old name is still correct if the user
    /// hasn't moved a block.
    private static func buildAmbientLocationSnapshot(
        _ location: AmbientLocationService
    ) -> AssistantContext.AmbientLocationSnapshot? {
        let rawLoc = location.cachedLocation(maxAgeSec: 600)
        let road = location.cachedResolvedAddress(maxAgeSec: 600)
        guard rawLoc != nil || road != nil else { return nil }
        return AssistantContext.AmbientLocationSnapshot(
            road: road?.road,
            nearestCrossStreet: road?.nearestCrossStreet,
            locality: road?.locality,
            subdivision: road?.subdivision ?? road?.subLocality ?? road?.areaOfInterest,
            administrativeArea: road?.administrativeArea,
            country: road?.country,
            headingCardinal: cardinalDirection(courseDegrees: rawLoc?.course),
            headingDegrees: (rawLoc?.course ?? -1) >= 0 ? rawLoc?.course : nil,
            speedMS: (rawLoc?.speed ?? -1) >= 0 ? rawLoc?.speed : nil,
            altitudeMeters: rawLoc?.altitude,
            accuracyMeters: rawLoc?.horizontalAccuracy,
            ageSeconds: snapshotAgeSeconds(rawLoc: rawLoc, road: road)
        )
    }

    /// Eight-point compass label, or nil when the course is unknown (CoreLocation
    /// reports a negative course when it has no heading).
    private static func cardinalDirection(courseDegrees: Double?) -> String? {
        guard let course = courseDegrees, course >= 0 else { return nil }
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((course + 22.5).truncatingRemainder(dividingBy: 360) / 45)
        return dirs[max(0, min(7, index))]
    }

    /// How stale the snapshot is: prefer the raw fix's timestamp, fall back to
    /// when the address was resolved.
    private static func snapshotAgeSeconds(rawLoc: CLLocation?, road: RoadGeocodingService.RoadContext?) -> Int? {
        if let last = rawLoc?.timestamp { return Int(Date().timeIntervalSince(last)) }
        guard let observed = road?.observedAt else { return nil }
        return Int(Date().timeIntervalSince(observed))
    }

    /// Read an `AnalysisSummary` from the shared cache, or compute one if missing
    /// or stale. The cache is read and written with the session's fingerprint
    /// combined with every other generator input (recent sessions, sleep and
    /// sleep trend, training context, live load, baseline), so after a rescore,
    /// a tag, sleep or vitals change, a workout that moves the live load or a
    /// new night that moves the baseline, the summary is regenerated rather
    /// than quoting old causes. Always writes back on compute so the next read
    /// is a hit.
    ///
    /// The assistant reads the summary in English whatever the app language:
    /// the fingerprint and the generator both run inside
    /// `NarrativeLanguage.english`, so this entry never matches a summary
    /// Morning Results cached in the display language.
    private static func computeOrFetchSummary(
        cache: SharedSummaryCache,
        session: HRVSession?,
        recentSessions: [HRVSession],
        sleepInput: AnalysisSleepInput,
        sleepTrend: AnalysisSleepTrendInput?,
        trainingContext: TrainingContext?,
        userSettings: UserSettings,
        liveLoadSnapshot: TrainingLoadRegistry.TrainingLoad? = nil,
        baselineStats: BaselineTracker.RecoveryBaselineStats? = nil
    ) -> AssistantContext.AnalysisSummarySnapshot? {
        guard let session, let result = session.analysisResult else { return nil }
        let training = Self.trainingContext(for: session, live: trainingContext)
        let nightAge = cache.sharing.nightSettings(of: session, settings: userSettings).userAge
        return NarrativeLanguage.english { () -> AssistantContext.AnalysisSummarySnapshot? in
            let inputs = generatorInputsHash(recentSessions: recentSessions, sleep: sleepInput, sleepTrend: sleepTrend,
                                             training: training, liveLoad: liveLoadSnapshot, baselineStats: baselineStats)
            let fingerprint = cache.fingerprint(for: session, inputs: inputs, age: nightAge)
            if let cached = cache.cache.get(forSessionId: session.id, matching: fingerprint) {
                return mapSummary(cached)
            }
            let summary = AnalysisSummaryGenerator(
                result: result, session: session, recentSessions: recentSessions,
                selectedTags: Set(session.tags), sleep: sleepInput, sleepTrend: sleepTrend, trainingContext: training,
                userAge: nightAge, biologicalSex: userSettings.biologicalSex, liveLoadSnapshot: liveLoadSnapshot,
                canonicalBaselineRMSSD: baselineStats.map { exp($0.lnRmssdMean) }, canonicalBaselineHR: baselineStats.map(\.meanHRBaseline),
                canonicalBaselineLnSD: baselineStats.map(\.lnRmssdSD)
            ).generate()
            cache.cache.set(summary, forSessionId: session.id, fingerprint: fingerprint)
            return mapSummary(summary)
        }
    }

    /// What the generator reads besides the session itself. Recent sessions
    /// are hashed with their own fingerprints inside `NarrativeLanguage.english`
    /// like the caller, so a rescored night changes the value too.
    private static func generatorInputsHash(
        recentSessions: [HRVSession],
        sleep: AnalysisSleepInput,
        sleepTrend: AnalysisSleepTrendInput?,
        training: TrainingContext?,
        liveLoad: TrainingLoadRegistry.TrainingLoad?,
        baselineStats: BaselineTracker.RecoveryBaselineStats?
    ) -> Int {
        var hasher = Hasher()
        for recent in recentSessions {
            hasher.combine(recent.id)
            hasher.combine(AnalysisSummaryCache.fingerprint(for: recent))
        }
        combineSleep(sleep, trend: sleepTrend, into: &hasher)
        combineLoad(training: training, liveLoad: liveLoad, baselineStats: baselineStats, into: &hasher)
        return hasher.finalize()
    }

    private static func combineSleep(_ sleep: AnalysisSleepInput, trend: AnalysisSleepTrendInput?, into hasher: inout Hasher) {
        hasher.combine(sleep.totalSleepMinutes)
        hasher.combine(sleep.inBedMinutes)
        hasher.combine(sleep.deepSleepMinutes)
        hasher.combine(sleep.remSleepMinutes)
        hasher.combine(sleep.awakeMinutes)
        hasher.combine(sleep.sleepEfficiency)
        hasher.combine(trend?.averageSleepMinutes)
        hasher.combine(trend?.averageDeepSleepMinutes)
        hasher.combine(trend?.averageEfficiency)
        hasher.combine(trend?.trend.rawValue)
        hasher.combine(trend?.nightsAnalyzed)
    }

    private static func combineLoad(
        training: TrainingContext?,
        liveLoad: TrainingLoadRegistry.TrainingLoad?,
        baselineStats: BaselineTracker.RecoveryBaselineStats?,
        into hasher: inout Hasher
    ) {
        hasher.combine(training.map { [$0.atl, $0.ctl, $0.tsb, $0.yesterdayLoad] })
        hasher.combine(training?.vo2Max)
        hasher.combine(training?.daysSinceHardWorkout)
        hasher.combine(liveLoad.map { [$0.atl, $0.ctl, $0.tsb] })
        hasher.combine(liveLoad?.acwr)
        hasher.combine(liveLoad?.todayTrimp)
        hasher.combine(liveLoad.map { [$0.monotony, $0.strain] })
        hasher.combine(liveLoad?.trainedSinceReading)
        hasher.combine(baselineStats.map { [$0.lnRmssdMean, $0.lnRmssdSD, $0.meanHRBaseline, $0.meanHRSD] })
        hasher.combine(baselineStats?.daysInWindow)
    }

    private static func mapSummary(_ summary: AnalysisSummaryGenerator.AnalysisSummary) -> AssistantContext.AnalysisSummarySnapshot {
        AssistantContext.AnalysisSummarySnapshot(
            analysisTitle: summary.analysisTitle,
            diagnosticScore: summary.diagnosticScore,
            analysisExplanation: summary.analysisExplanation,
            probableCauses: summary.probableCauses.map {
                .init(cause: $0.cause, confidence: $0.confidence, explanation: $0.explanation)
            },
            keyFindings: summary.keyFindings,
            actionableSteps: summary.actionableSteps,
            trendInsight: summary.trendInsight
        )
    }
}

extension ContextBuilder {
    // MARK: - Builders

    private static func buildUserProfile(
        settings: UserSettings,
        customTagNames: [String],
        effectiveVO2Max: Double?
    ) -> AssistantContext.UserProfileSnapshot {
        AssistantContext.UserProfileSnapshot(
            age: settings.age,
            biologicalSex: settings.biologicalSex?.rawValue,
            fitnessLevel: settings.fitnessLevel?.rawValue,
            vo2Max: effectiveVO2Max,
            typicalSleepHours: settings.typicalSleepHours,
            customTagNames: customTagNames,
            maxHR: settings.effectiveMaxHR,
            maxHRIsUserOverride: (settings.maxHR ?? 0) >= MaxHeartRate.minimumUserEntered,
            unitsPreference: UnitsPreferenceStore.current.resolved.rawValue,
            onTrainingBreak: settings.isOnTrainingBreak,
            trainingBreakReason: settings.trainingBreakReason,
            sleepIntegrationEnabled: settings.enableSleepIntegration,
            trainingLoadIntegrationEnabled: settings.enableTrainingLoadIntegration,
            comebackModeActive: settings.isComebackModeActive,
            comebackModeDayInWindow: comebackDayInWindow(settings),
            scoreAlgorithmVersion: ScoringVersion.current, // HRV/Sleep/Vitals 60/25/15
            scoreHistoryRecomputed: settings.hasRunScoreHistoryRecompute,
            trainingGoal: "\(settings.trainingGoal.rawValue) — \(settings.trainingGoal.blurb)"
        )
    }

    /// Derive Comeback day-in-window from the start date so
    /// the AI can phrase "5 days into a 21-day comeback" instead of just
    /// "comeback is on".
    private static func comebackDayInWindow(_ settings: UserSettings) -> Int? {
        guard settings.isComebackModeActive,
              let start = settings.comebackModeStartDate else { return nil }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return cal.dateComponents([.day], from: cal.startOfDay(for: start), to: today).day
    }

    /// Build the compact workout-history array fed into the Assistant so it
    /// can answer "what runs have I done this week?" without reloading the
    /// heavy HRVSession objects. Includes per-session avg pace / avg HR /
    /// TRIMP / METs — derived live from samples when available.
    ///
    /// Separate from `recent`, which is HRV-flavoured. Builds from the same
    /// sessions array so we don't re-query the archive.
    private static func buildWorkoutHistory(
        sessions: [HRVSession], settings: UserSettings
    ) -> [AssistantContext.WorkoutHistoryEntry] {
        sessions
            .filter { $0.sessionType == .workout }
            .sorted { $0.startDate > $1.startDate }
            .prefix(30)
            .map { workoutHistoryEntry($0, settings: settings) }
    }

    /// One workout as a history entry. Duration, pace and calories use the
    /// active (un-paused) time, as the workout card does.
    private static func workoutHistoryEntry(_ s: HRVSession, settings: UserSettings) -> AssistantContext.WorkoutHistoryEntry {
        let meta = s.workoutMetadata
        let duration = WorkoutActiveTime.seconds(metadata: meta, wallClock: s.duration).map { Int($0) }
        let derived = derivedSampleMetrics(samples: meta?.samples ?? [])
        let hrr = meta?.hrrReadings(shownFrom: settings.hrrBaseline)
        return AssistantContext.WorkoutHistoryEntry(
            date: s.startDate, sport: meta?.sport.rawValue ?? "unknown", durationSec: duration,
            distanceMeters: meta?.distanceMeters, elevationGainMeters: meta?.elevationGainMeters,
            averageHR: derived.avgHR ?? s.meanHR, maxHRInSession: derived.maxHR,
            averagePaceSecPerKm: paceSecPerKm(distance: meta?.distanceMeters, durationSec: duration),
            trimp: meta?.luciaTRIMP, hrTSS: meta?.hrTSS, decouplingPercent: meta?.driftDecouplingPercent,
            avgMETs: derived.avgMETs, estimatedCalories: WorkoutEnergy.activeKilocalories(of: meta, settingsWeightKg: settings.effectiveBodyWeightKg),
            avgPowerWatts: meta?.averagePowerWatts, normalizedPowerWatts: meta?.normalizedPowerWatts,
            peakPowerWatts: meta?.peakPowerWatts, powerTSS: meta?.powerTSS,
            intensityFactor: meta?.intensityFactor,
            avgCadenceSpm: derived.avgCadenceSpm, alpha1Mean: derived.alpha1Mean,
            hrr1MinDrop: hrr?.bestAtOneMinute?.shownDrop,
            hrr2MinDrop: hrr?.recoveryAtTwoMinutes?.shownDrop,
            hrrMeasuredFrom: hrr?.measuredFrom,
            workoutFeeling: meta?.workoutFeeling, workoutFeelingNote: meta?.workoutFeelingNote
        )
    }

    /// Everything the per-tick sample series yields.
    private struct DerivedSampleMetrics {
        var avgHR: Double?
        var maxHR: Int?
        var avgMETs: Double?
        var avgCadenceSpm: Int?
        var alpha1Mean: Double?
    }

    /// `avgHR` is the simple average of the HR sample series, the Avg HR the
    /// workout summary and report show. The caller falls back to `s.meanHR`
    /// (`analysisResult.timeDomain.meanHR`) only for a workout with no HR
    /// samples.
    ///
    /// Average cadence and α1 mean come from the same per-tick
    /// samples. Nil when no samples were captured (legacy sessions) or none of
    /// the samples carried that value (no foot-pod / no bike sensor).
    private static func derivedSampleMetrics(samples: [WorkoutSample]) -> DerivedSampleMetrics {
        var out = DerivedSampleMetrics()
        let hrs = samples.compactMap { $0.heartRate }
        out.maxHR = hrs.max()
        if !hrs.isEmpty { out.avgHR = Double(hrs.reduce(0, +)) / Double(hrs.count) }
        let mets = samples.compactMap { $0.mets }
        if !mets.isEmpty { out.avgMETs = mets.reduce(0, +) / Double(mets.count) }
        let cadences = samples.compactMap { $0.cadenceStepsPerMin }
        if !cadences.isEmpty {
            out.avgCadenceSpm = Int(round(Double(cadences.reduce(0, +)) / Double(cadences.count)))
        }
        let alphas = samples.compactMap { $0.alpha1 }
        if !alphas.isEmpty { out.alpha1Mean = alphas.reduce(0, +) / Double(alphas.count) }
        return out
    }

    /// Seconds per kilometre, or nil when the workout is too short to make the
    /// figure meaningful.
    private static func paceSecPerKm(distance: Double?, durationSec: Int?) -> Double? {
        guard let dist = distance, dist > 100, let dur = durationSec, dur > 10 else { return nil }
        return Double(dur) * 1000.0 / dist
    }

    private static func buildSessionSnapshot(
        session: HRVSession,
        trainingFallback: TrainingContext?,
        liveLoad: TrainingLoadRegistry.TrainingLoad?,
        temperatureUnit: TemperatureUnit
    ) -> AssistantContext.SessionSnapshot {
        let result = session.analysisResult
        return AssistantContext.SessionSnapshot(
            id: session.id, startDate: session.startDate, endDate: session.endDate,
            sessionType: session.sessionType.rawValue,
            recoveryScore: session.recoveryScore, scoreTier: session.scoreBreakdown?.tier,
            scoreFactors: scoreFactorSnapshots(session, temperatureUnit: temperatureUnit),
            scorePenalties: NarrativeLanguage.english { session.scoreBreakdown?.displayPenalties } ?? [],
            scoreMessage: englishScoreMessage(session, liveLoad: liveLoad),
            timeDomain: timeDomainSnapshot(result), frequencyDomain: frequencyDomainSnapshot(result),
            nonlinear: nonlinearSnapshot(result), ansMetrics: ansSnapshot(result),
            overnightHR: overnightHRSnapshot(session: session, result: result),
            sleep: sleepSnapshot(for: session), vitals: vitalsSnapshot(for: session),
            training: trainingSnapshot(session: session, fallback: trainingFallback),
            tags: session.tags.map(\.name), notes: session.notes,
            morningFeeling: session.morningFeeling,
            morningFeelingTags: (session.morningFeelingTags ?? []).map(\.rawValue),
            hrvDataQuality: session.hrvDataQuality?.rawValue,
            perceivedReadiness: session.perceivedReadiness, artifactPercentage: result?.artifactPercentage
        )
    }

    private static func timeDomainSnapshot(
        _ result: HRVAnalysisResult?
    ) -> AssistantContext.TimeDomainSnapshot? {
        result.map {
            AssistantContext.TimeDomainSnapshot(
                rmssd: $0.timeDomain.rmssd,
                sdnn: $0.measuredSDNN,
                pnn50: $0.measuredPNN50,
                meanRR: $0.measured($0.timeDomain.meanRR, as: .meanRR),
                meanHR: $0.measured($0.timeDomain.meanHR, as: .meanHR)
            )
        }
    }

    private static func frequencyDomainSnapshot(
        _ result: HRVAnalysisResult?
    ) -> AssistantContext.FrequencyDomainSnapshot? {
        result?.frequencyDomain.map {
            AssistantContext.FrequencyDomainSnapshot(
                lf: $0.lf, hf: $0.hf, lfHfRatio: $0.lfHfRatio, totalPower: $0.totalPower
            )
        }
    }

    private static func nonlinearSnapshot(
        _ result: HRVAnalysisResult?
    ) -> AssistantContext.NonlinearSnapshot? {
        result.map {
            AssistantContext.NonlinearSnapshot(
                sd1: $0.measured($0.nonlinear.sd1, as: .sd1),
                sd2: $0.measured($0.nonlinear.sd2, as: .sd2),
                sd1Sd2Ratio: $0.measured($0.nonlinear.sd1Sd2Ratio, as: .sd1Sd2Ratio),
                dfaAlpha1: $0.nonlinear.dfaAlpha1,
                dfaAlpha2: $0.nonlinear.dfaAlpha2,
                sampleEntropy: $0.nonlinear.sampleEntropy
            )
        }
    }

    private static func ansSnapshot(
        _ result: HRVAnalysisResult?
    ) -> AssistantContext.ANSMetricsSnapshot? {
        result?.ansMetrics.map {
            AssistantContext.ANSMetricsSnapshot(
                stressIndex: $0.stressIndex,
                pnsIndex: $0.pnsIndex,
                snsIndex: $0.snsIndex,
                readinessScore: $0.readinessScore,
                respirationRate: $0.respirationRate,
                nocturnalHRDip: $0.nocturnalHRDip
            )
        }
    }

    /// The training context that belongs to `session`: its own frozen
    /// snapshot (the load as of that reading), else the live one only when
    /// the session is from today. An older session without a snapshot gets
    /// none rather than another day's ATL/CTL, and the live context never
    /// outranks a session's frozen one.
    static func trainingContext(
        for session: HRVSession, live: TrainingContext?, now: Date = Date()
    ) -> TrainingContext? {
        if let frozen = session.trainingSnapshot { return frozen }
        let sessionDay = session.endDate ?? session.startDate
        return Calendar.current.isDate(sessionDay, inSameDayAs: now) ? live : nil
    }

    /// The session's own training context (see `trainingContext(for:live:)`).
    private static func trainingSnapshot(
        session: HRVSession,
        fallback: TrainingContext?
    ) -> AssistantContext.TrainingSnapshot? {
        trainingContext(for: session, live: fallback).map { t in
            AssistantContext.TrainingSnapshot(
                atl: t.atl,
                ctl: t.ctl,
                tsb: t.tsb,
                acwr: t.acuteChronicRatio,
                yesterdayTrimp: t.yesterdayLoad,
                daysSinceHardWorkout: t.daysSinceHardWorkout,
                vo2Max: t.vo2Max
            )
        }
    }

    private static func scoreFactorSnapshots(
        _ session: HRVSession, temperatureUnit: TemperatureUnit
    ) -> [AssistantContext.ScoreFactorSnapshot] {
        session.scoreBreakdown?.factors.map { f in
            .init(
                label: f.label,
                detail: NarrativeLanguage.english { f.displayDetail(temperatureUnit: temperatureUnit) },
                score: f.score,
                weight: f.weight,
                impact: impactString(f.impact),
                contribution: f.contribution
            )
        } ?? []
    }

    private static func buildLiteSnapshot(
        session: HRVSession, liveLoad: TrainingLoadRegistry.TrainingLoad?, title: String?
    ) -> AssistantContext.SessionSnapshotLite {
        let snapshot = session.sleepSnapshot
        return AssistantContext.SessionSnapshotLite(
            date: session.startDate,
            sessionType: session.sessionType.rawValue,
            recoveryScore: session.recoveryScore,
            rmssd: session.analysisResult?.timeDomain.rmssd,
            meanHR: session.analysisResult.flatMap { $0.measured($0.timeDomain.meanHR, as: .meanHR) },
            stressIndex: session.analysisResult?.ansMetrics?.stressIndex,
            sleepMinutes: snapshot?.nightSleepMinutes, morningFeeling: session.morningFeeling,
            tags: session.tags.map(\.name),
            atl: session.trainingSnapshot?.atl, ctl: session.trainingSnapshot?.ctl,
            tsb: session.trainingSnapshot?.tsb, acwr: session.trainingSnapshot?.acuteChronicRatio,
            yesterdayTrimp: session.trainingSnapshot?.yesterdayLoad,
            analysisTitle: title, scoreMessage: englishScoreMessage(session, liveLoad: liveLoad),
            deepSleepMinutes: snapshot?.deepSleepMinutes, remSleepMinutes: snapshot?.remSleepMinutes,
            coreSleepMinutes: coreSleepMinutes(snapshot), awakeMinutes: snapshot?.awakeMinutes,
            nocturnalDipPercent: session.analysisResult?.ansMetrics?.nocturnalHRDip
        )
    }

    /// The breakdown's advice in English, for the model, worded with the
    /// shared advice gate's read of the load, as the recovery card words it:
    /// today's session against the live load (the frozen one while the cache
    /// is cold), a past session against the load frozen with it.
    private static func englishScoreMessage(_ session: HRVSession, liveLoad: TrainingLoadRegistry.TrainingLoad?) -> String? {
        guard let breakdown = session.scoreBreakdown else { return nil }
        let advice = TrainingAdviceGate.assess(.about(session, live: liveLoad))
        return NarrativeLanguage.english { ScoreBreakdownCopy.message(for: breakdown, advice: advice) }
    }

    /// Core sleep derived the same way Archive does — sum per-segment when
    /// present, otherwise total − deep − REM.
    private static func coreSleepMinutes(_ snapshot: SleepData?) -> Int? {
        if let snap = snapshot {
            let summed = snap.effectiveSegments.compactMap(\.coreSleepMinutes).reduce(0, +)
            if summed > 0 { return summed }
        }
        guard let total = snapshot?.nightSleepMinutes,
              let deep = snapshot?.deepSleepMinutes,
              let rem = snapshot?.remSleepMinutes else { return nil }
        return max(0, total - deep - rem)
    }

    private static func buildBaselineSnapshot(
        baseline: BaselineTracker.Baseline?,
        stats: BaselineTracker.RecoveryBaselineStats?
    ) -> AssistantContext.BaselineSnapshot? {
        guard baseline != nil || stats != nil else { return nil }
        return AssistantContext.BaselineSnapshot(
            lnRmssdMean: stats?.lnRmssdMean,
            lnRmssdSD: stats?.lnRmssdSD,
            lnRmssdCV7Day: stats?.lnRmssdCV7Day,
            meanHRBaseline: stats?.meanHRBaseline,
            meanHRSD: stats?.meanHRSD,
            daysInWindow: stats?.daysInWindow ?? 0,
            lastDataPointDate: stats?.lastDataPointDate,
            rmssdBaseline: baseline?.rmssd,
            sdnnBaseline: baseline?.sdnn,
            dfaAlpha1Baseline: baseline?.dfaAlpha1,
            stressIndexBaseline: baseline?.stressIndex
        )
    }

    private static func buildTrendSnapshot(
        summary: TrendAnalyzer.TrendSummary,
        periodLabel: String
    ) -> AssistantContext.TrendSnapshot {
        var metrics: [AssistantContext.TrendSnapshot.MetricTrend] = [
            mapStat(summary.rmssdStats),
            mapStat(summary.sdnnStats),
            mapStat(summary.hrStats)
        ]
        if let s = summary.lfHfStats { metrics.append(mapStat(s)) }
        if let s = summary.dfaAlpha1Stats { metrics.append(mapStat(s)) }
        if let s = summary.stressStats { metrics.append(mapStat(s)) }
        if let s = summary.readinessStats { metrics.append(mapStat(s)) }

        return AssistantContext.TrendSnapshot(
            period: periodLabel,
            dataPointCount: summary.dataPoints.count,
            overallTrend: summary.overallTrend.rawValue,
            metrics: metrics,
            insights: summary.insights
        )
    }

    private static func mapStat(_ s: TrendAnalyzer.TrendStatistics) -> AssistantContext.TrendSnapshot.MetricTrend {
        AssistantContext.TrendSnapshot.MetricTrend(
            metric: s.metric,
            count: s.count,
            mean: s.mean,
            standardDeviation: s.standardDeviation,
            min: s.min,
            max: s.max,
            trend: s.trend.rawValue,
            trendSlope: s.trendSlope,
            coefficientOfVariation: s.coefficientOfVariation,
            baseline: s.baseline,
            deviationFromBaseline: s.deviationFromBaseline
        )
    }

    private static func impactString(_ impact: RecoveryScoreCalculator.ScoreFactor.Impact) -> String {
        switch impact {
        case .positive: "positive"
        case .neutral: "neutral"
        case .negative: "negative"
        }
    }
}

// MARK: - Session sub-snapshots
//
// Built separately so `buildSessionSnapshot` reads as the list of things a
// session snapshot contains, rather than as the arithmetic for each of them.

extension ContextBuilder {
    /// Recovery vitals. Wrist temperature is reported as a deviation from the
    /// user's own baseline, and left out without one: the raw reading is an
    /// offset from a population 36.5 °C, not from the user.
    private static func vitalsSnapshot(for session: HRVSession) -> AssistantContext.VitalsSnapshot? {
        session.vitalsSnapshot.map { v in
            AssistantContext.VitalsSnapshot(
                respiratoryRate: v.respiratoryRate,
                respiratoryRateBaseline: v.respiratoryRateBaseline,
                oxygenSaturation: v.oxygenSaturation,
                oxygenSaturationMin: v.oxygenSaturationMin,
                wristTemperatureDeviation: v.wristTemperatureDeviation,
                restingHeartRate: v.restingHeartRate
            )
        }
    }

    /// Whole-recording HR summary — nadir plus min/max/mean across the FULL
    /// session, not the analysis window. Persisted on the analysis result by
    /// `HRVAnalysisPipeline.attachOvernightHRStats`.
    ///
    /// Wall-clock time of the nadir comes from session start + offset, but when
    /// `rrSeries` is loaded its `wallClockTime(forTMs:)` mapping wins, because
    /// that one honours data gaps.
    private static func overnightHRSnapshot(
        session: HRVSession,
        result: HRVAnalysisResult?
    ) -> AssistantContext.OvernightHRSnapshot? {
        guard let r = result, let nadir = r.overnightNadirHR,
              let min = r.overnightMinHR, let max = r.overnightMaxHR,
              let mean = r.overnightMeanHR
        else { return nil }
        let nadirAt: Date? = {
            guard let offsetMs = r.overnightNadirTimeMs else { return nil }
            if let series = session.rrSeries {
                return series.wallClockTime(forTMs: offsetMs)
            }
            return session.startDate.addingTimeInterval(TimeInterval(offsetMs) / 1000.0)
        }()
        return AssistantContext.OvernightHRSnapshot(
            nadirBPM: nadir,
            nadirAt: nadirAt,
            minBPM: min,
            maxBPM: max,
            meanBPM: mean
        )
    }

    /// Sleep totals for the assistant context.
    ///
    /// `SleepData.sleepEfficiency` is stored as 0–100 (percent). The
    /// assistant-context field is documented 0–1 (fraction) and the renderers
    /// multiply by 100 before appending "%". Passing the raw percent through
    /// would put "9592%" in the prompt. The conversion belongs here, at the
    /// seam. Efficiency is
    /// nil when the night's wake was not measured.
    private static func sleepSnapshot(for session: HRVSession) -> AssistantContext.SleepSnapshot? {
        session.sleepSnapshot.map { sleep in
            AssistantContext.SleepSnapshot(
                totalSleepMinutes: sleep.nightSleepMinutes,
                inBedMinutes: sleep.inBedMinutes,
                deepSleepMinutes: sleep.deepSleepMinutes,
                remSleepMinutes: sleep.remSleepMinutes,
                awakeMinutes: sleep.awakeMinutes,
                sleepEfficiency: sleep.measuredSleepEfficiency.map { $0 / 100.0 },
                isShortSleep: sleep.nightSleepMinutes > 0
                    && sleep.nightSleepMinutes < HRVThresholds.sleepShortMinutes,
                isFragmented: sleep.awakeMinutes > HRVThresholds.sleepFragmentedAwakeMinutes
            )
        }
    }
}
