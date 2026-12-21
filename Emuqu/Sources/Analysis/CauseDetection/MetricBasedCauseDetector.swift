import Foundation

/// Detects causes based on HRV metrics (without user tags)
/// Single Responsibility: only handles metric-based cause detection
final class MetricBasedCauseDetector: CauseDetectionStrategy {
    /// Stress index above which very low HRV reads as the strongest
    /// single-night pattern ("Very Low HRV with High Stress Index").
    private static let highStressIndex = 250.0
    /// Stress index above which reduced HRV reads as "Low HRV with Elevated
    /// Stress Index".
    private static let lowHRVStressIndex = 220.0
    /// Stress index above which low HRV without a sympathetic shift reads as
    /// the fluid/fasting pattern.
    private static let dehydrationStressIndex = 180.0
    /// DFA α1 above which low HRV and low pNN50 read as accumulated load.
    private static let trainingLoadDFAAlpha1 = 1.1
    /// The decline walk counts consecutive nights; an older reading more than
    /// this far before the newer one is a gap, and the walk stops there.
    private static let maxNightGap: TimeInterval = 36 * 3_600

    func detectCauses(in context: CauseDetectionContext) -> [DetectedCause] {
        // Skip for good readings
        if context.isGoodReading || context.isExcellentReading {
            return []
        }

        var causes: [DetectedCause] = []

        causes.append(contentsOf: detectPossibleIllness(in: context))
        causes.append(contentsOf: detectUntaggedStress(in: context))
        causes.append(contentsOf: detectPossibleSleepDebt(in: context))
        causes.append(contentsOf: detectTrainingLoad(in: context))
        causes.append(contentsOf: detectDehydration(in: context))

        return causes
    }

    // MARK: - Illness Detection

    private func detectPossibleIllness(in context: CauseDetectionContext) -> [DetectedCause] {
        // Skip if the user already tagged illness.
        guard !context.selectedTags.containsSystemTag(ReadingTag.illness) else { return [] }
        let signals = detectIllnessPattern(in: context)
        if let cause = strongIllnessCause(context: context, signals: signals) { return [cause] }
        if let cause = moderateIllnessCause(context: context, signals: signals) { return [cause] }
        if let cause = weakIllnessCause(context: context, signals: signals) { return [cause] }
        return []
    }

    /// Strong pattern: 3+ consecutive declines with low HRV and high stress.
    private func strongIllnessCause(
        context: CauseDetectionContext,
        signals illnessSignals: IllnessSignals
    ) -> DetectedCause? {
        guard illnessSignals.consecutiveDeclines >= 3,
              context.rmssd < HRVThresholds.rmssdGood,
              let stress = context.stressIndex, stress > HRVThresholds.stressIndexElevated else { return nil }
        return DetectedCause(
            cause: String(localized: "Sustained HRV Decline", bundle: NarrativeLanguage.bundle),
            confidence: .moderateHigh,
            explanation: String(localized: "Your HRV has declined for \(illnessSignals.consecutiveDeclines) consecutive days (\(NarrativeLanguage.number(illnessSignals.totalDeclinePercent))% total drop) alongside elevated stress markers. Common causes are a run of hard training, short or poor sleep, alcohol, ongoing stress or travel, and sometimes the start of an illness. Worth watching rather than acting on.", bundle: NarrativeLanguage.bundle),
            rankingWeight: 0.72
        )
    }

    /// Moderate pattern: 2+ declines with low HRV or elevated HR.
    private func moderateIllnessCause(
        context: CauseDetectionContext,
        signals illnessSignals: IllnessSignals
    ) -> DetectedCause? {
        guard illnessSignals.consecutiveDeclines >= 2,
              context.rmssd < HRVThresholds.rmssdReduced || illnessSignals.hrElevated else { return nil }
        let days = illnessSignals.consecutiveDeclines
        let explanation = if illnessSignals.hrElevated {
            String(localized: "Your HRV has dropped for \(days) days in a row and your resting HR is elevated (+\(NarrativeLanguage.number(illnessSignals.hrIncrease)) bpm). This usually follows a run of hard training, short or poor sleep, alcohol, stress or travel, and sometimes the start of an illness; the numbers alone cannot tell you which.", bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "Your HRV has dropped for \(days) days in a row. This usually follows a run of hard training, short or poor sleep, alcohol, stress or travel, and sometimes the start of an illness; the numbers alone cannot tell you which.", bundle: NarrativeLanguage.bundle)
        }
        return DetectedCause(
            cause: illnessSignals.hrElevated
                ? String(localized: "Sustained HRV and Resting-HR Shift", bundle: NarrativeLanguage.bundle)
                : String(localized: "Multi-Day HRV Decline", bundle: NarrativeLanguage.bundle),
            confidence: .moderateHigh,
            explanation: explanation,
            rankingWeight: 0.72
        )
    }

    /// The weaker single-signal patterns, in descending confidence.
    private func weakIllnessCause(
        context: CauseDetectionContext,
        signals illnessSignals: IllnessSignals
    ) -> DetectedCause? {
        // Very low HRV with high stress.
        if context.rmssd < HRVThresholds.rmssdLow, let stress = context.stressIndex, stress > Self.highStressIndex {
            return immuneResponseCause()
        }
        // Elevated HR with high stress.
        if illnessSignals.hrElevated, let stress = context.stressIndex, stress > HRVThresholds.stressIndexElevated,
           context.rmssd < HRVThresholds.rmssdGood {
            return elevatedRestingHRCause(signals: illnessSignals)
        }
        // Low HRV with elevated stress.
        guard context.rmssd < HRVThresholds.rmssdReduced,
              let stress = context.stressIndex, stress > Self.lowHRVStressIndex else { return nil }
        return DetectedCause(
            cause: String(localized: "Low HRV with Elevated Stress Index", bundle: NarrativeLanguage.bundle),
            confidence: .moderate,
            explanation: String(localized: "Reduced HRV alongside an elevated stress index. Common causes are hard training, short or poor sleep, alcohol, stress or travel, and sometimes the start of an illness.", bundle: NarrativeLanguage.bundle),
            rankingWeight: 0.45
        )
    }

    private func immuneResponseCause() -> DetectedCause {
        DetectedCause(
            cause: String(localized: "Very Low HRV with High Stress Index", bundle: NarrativeLanguage.bundle),
            confidence: .high,
            explanation: String(localized: "Very low HRV alongside high stress markers. The usual causes are hard training, short or poor sleep, alcohol, stress or travel, and sometimes the start of an illness. If you feel unwell, rest, and talk to a clinician about symptoms that concern you.",
                bundle: NarrativeLanguage.bundle),
            rankingWeight: 0.75
        )
    }

    private func elevatedRestingHRCause(signals illnessSignals: IllnessSignals) -> DetectedCause {
        DetectedCause(
            cause: String(localized: "Elevated Resting HR", bundle: NarrativeLanguage.bundle),
            confidence: .moderate,
            explanation: String(localized: "Your resting HR is \(NarrativeLanguage.number(illnessSignals.hrIncrease)) bpm above your average. Combined with elevated stress markers, this most often follows hard training, short sleep, alcohol, stress, heat or travel, and sometimes the start of an illness.", bundle: NarrativeLanguage.bundle),
            rankingWeight: 0.55
        )
    }

    /// Overnight-only. Illness/RHR trends must compare resting nights, not
    /// workouts — a workout's crushed RMSSD or elevated HR in this sequence
    /// would fabricate a "consecutive decline" or mask an elevated resting HR.
    /// `.preSleep` / `.insufficient` partials carry awake RMSSD, so one between
    /// two real nights would read as a decline; they are left out too.
    /// `recentSessions` holds only the nights before tonight, so tonight's
    /// reading starts the decline walk and two earlier nights are enough.
    /// A night split into two recordings is one step of the walk: the other
    /// half of tonight is left out, and of an earlier split night only the
    /// longer half is kept (`DashboardSessionPolicy.oneOvernightPerNight`).
    private func detectIllnessPattern(in context: CauseDetectionContext) -> IllnessSignals {
        let none = IllnessSignals(consecutiveDeclines: 0, totalDeclinePercent: 0, hrElevated: false, hrIncrease: 0)
        let sortedSessions = earlierNights(in: context)
        guard sortedSessions.count >= 2 else { return none }
        let declines = consecutiveDeclines(from: context.rmssd, at: context.session.startDate, in: sortedSessions)
        let hr = hrElevation(context: context)
        // When the severe detector reports "Elevated HR + Low HRV", the same
        // resting-HR rise is not reported again here.
        let reportedAsSevere = SevereCauseDetector.elevatedHRWithLowHRV(in: context) != nil
        return IllnessSignals(
            consecutiveDeclines: declines.count,
            totalDeclinePercent: declines.totalPercent,
            hrElevated: hr.elevated && !reportedAsSevere,
            hrIncrease: hr.increase
        )
    }

    /// The complete, analysed, HRV-reliable overnights of the nights before
    /// tonight's (`DashboardSessionPolicy.nightDay`), one per night
    /// (`DashboardSessionPolicy.oneOvernightPerNight`), newest first.
    private func earlierNights(in context: CauseDetectionContext) -> [HRVSession] {
        let calendar = Calendar.current
        let tonight = DashboardSessionPolicy.nightDay(of: context.session, calendar: calendar)
        let candidates = context.recentSessions
            .filter { $0.sessionType == .overnight && $0.isReliableForHRVAggregates }
            .filter { $0.state == .complete && $0.analysisResult != nil }
            .filter { $0.id != context.session.id && DashboardSessionPolicy.nightDay(of: $0, calendar: calendar) != tonight }
        return DashboardSessionPolicy.oneOvernightPerNight(candidates, calendar: calendar)
            .sorted { $0.startDate > $1.startDate }
    }

    /// `sortedSessions` is NEWEST-first, so this walks backwards in time from
    /// tonight's `current` reading (started at `currentDate`). Each step must
    /// be the night before: an older reading more than `maxNightGap` before
    /// the newer one ends the walk, so readings days apart are not counted as
    /// "consecutive days".
    /// `newer` holds the more-recent morning already seen; `rmssd` is the
    /// older morning of the current iteration. A genuine illness signal is HRV
    /// FALLING as we approach today — i.e. the newer day is below the older day
    /// (newer < older × 0.95). The reversed test, `rmssd < newer × 0.95`, asks
    /// the opposite (older below newer) and so fires "Likely getting sick" on a
    /// RISING trend while missing real declines.
    ///
    /// The total drop is the change from the run's first morning to
    /// `current`, relative to that first morning: the daily drops compound,
    /// so adding their percentages overstates it (two 20 % drops are a 36 %
    /// drop, not 40 %).
    private func consecutiveDeclines(
        from current: Double, at currentDate: Date, in sortedSessions: [HRVSession]
    ) -> (count: Int, totalPercent: Double) {
        var consecutiveDeclines = 0
        var newer = current
        var newerDate = currentDate
        for night in sortedSessions.prefix(6) {
            guard let rmssd = night.rmssd,
                  newerDate.timeIntervalSince(night.startDate) <= Self.maxNightGap,
                  newer < rmssd * HRVThresholds.illnessDeclineThreshold else { break }
            consecutiveDeclines += 1
            newer = rmssd
            newerDate = night.startDate
        }
        let totalDeclinePercent = consecutiveDeclines > 0 && newer > 0 ? (newer - current) / newer * 100 : 0
        return (consecutiveDeclines, totalDeclinePercent)
    }

    /// Against `trendStats.avgHR`, the same resting-HR baseline the Key
    /// Findings quote (the canonical one when the caller passed it), so the
    /// two never show different deltas. With no prior HR history there is no
    /// baseline and no elevation is claimed: an average of 0 would read as
    /// ~+60 bpm and fabricate an illness signal.
    private func hrElevation(context: CauseDetectionContext) -> (elevated: Bool, increase: Double) {
        let stats = context.trendStats
        guard stats.hasData, stats.avgHR > 0, let currentHR = context.currentHR else { return (false, 0) }
        let hrIncrease = currentHR - stats.avgHR
        return (hrIncrease > HRVThresholds.hrElevationThreshold, hrIncrease)
    }

    // MARK: - Stress Detection

    private func detectUntaggedStress(in context: CauseDetectionContext) -> [DetectedCause] {
        var causes: [DetectedCause] = []

        // Skip if user already tagged stress
        if context.selectedTags.containsSystemTag(ReadingTag.stressed) {
            return causes
        }

        if let lfHf = context.lfHfRatio, lfHf > HRVThresholds.lfHfSympatheticDominance,
           let stress = context.stressIndex, stress > HRVThresholds.stressIndexElevated {
            causes.append(DetectedCause(
                cause: String(localized: "Unidentified Stress", bundle: NarrativeLanguage.bundle),
                confidence: .moderateHigh,
                explanation: String(localized: "Your stress index is elevated and nothing is tagged to explain it. Consider what might be weighing on you mentally.", bundle: NarrativeLanguage.bundle),
                rankingWeight: 0.65
            ))
        }

        return causes
    }

    // MARK: - Sleep Debt Detection

    private func detectPossibleSleepDebt(in context: CauseDetectionContext) -> [DetectedCause] {
        var causes: [DetectedCause] = []

        // Skip if the user tagged poor sleep (another cause covers it) or
        // last night's sleep data shows good sleep.
        if context.selectedTags.containsSystemTag(ReadingTag.poorSleep) || context.isGoodSleep {
            return causes
        }

        if context.rmssd < HRVThresholds.rmssdReduced,
           let alpha1 = context.dfaAlpha1, alpha1 > HRVThresholds.dfaAlpha1HighVariability {
            causes.append(DetectedCause(
                cause: String(localized: "Possible Sleep Debt", bundle: NarrativeLanguage.bundle),
                confidence: .moderate,
                explanation: String(localized: "Reduced HRV with disrupted heart rhythm patterns is characteristic of insufficient sleep.", bundle: NarrativeLanguage.bundle),
                rankingWeight: 0.55
            ))
        }

        return causes
    }

    // MARK: - Training Load Detection

    private func detectTrainingLoad(in context: CauseDetectionContext) -> [DetectedCause] {
        var causes: [DetectedCause] = []

        // Skip if user tagged post-exercise
        if context.selectedTags.containsSystemTag(ReadingTag.postExercise) {
            return causes
        }

        if context.rmssd < HRVThresholds.rmssdGood,
           let pnn50 = context.pnn50, pnn50 < HRVThresholds.pnn50Low,
           let alpha1 = context.dfaAlpha1, alpha1 > Self.trainingLoadDFAAlpha1 {
            causes.append(DetectedCause(
                cause: String(localized: "Accumulated Training Load", bundle: NarrativeLanguage.bundle),
                confidence: .lowModerate,
                explanation: String(localized: "If you've been training hard recently, your body may need extra recovery time.", bundle: NarrativeLanguage.bundle),
                rankingWeight: 0.4
            ))
        }

        return causes
    }

    // MARK: - Dehydration Detection

    private func detectDehydration(in context: CauseDetectionContext) -> [DetectedCause] {
        var causes: [DetectedCause] = []

        if context.rmssd < HRVThresholds.rmssdGood,
           let stress = context.stressIndex, stress > Self.dehydrationStressIndex,
           let lfHf = context.lfHfRatio, lfHf < HRVThresholds.lfHfOptimalUpper {
            causes.append(DetectedCause(
                cause: String(localized: "Dehydration or Fasting", bundle: NarrativeLanguage.bundle),
                confidence: .lowModerate,
                explanation: String(localized: "Low HRV without a strong sympathetic shift often follows too little fluid or a long gap since eating.", bundle: NarrativeLanguage.bundle),
                rankingWeight: 0.35
            ))
        }

        return causes
    }
}

// MARK: - Supporting Types

private struct IllnessSignals {
    let consecutiveDeclines: Int
    let totalDeclinePercent: Double
    let hrElevated: Bool
    let hrIncrease: Double
}
