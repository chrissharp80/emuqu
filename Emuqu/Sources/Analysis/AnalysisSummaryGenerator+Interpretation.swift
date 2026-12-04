import Foundation

// Age-adjusted interpretation: turning computed trend statistics into
// normative language, the half that carries the literature citations.

extension AnalysisSummaryGenerator {
    // MARK: - Age-Adjusted Interpretation

    /// Get age-adjusted HRV interpretation using injected age/sex
    var ageAdjustedInterpretation: RMSSDInterpretation {
        let sex: AgeAdjustedHRV.Sex? = switch biologicalSex {
        case .male: .male
        case .female: .female
        case .other: nil
        case nil: nil
        }
        return AgeAdjustedHRV.interpret(rmssd: result.timeDomain.rmssd, age: userAge, sex: sex)
    }

    /// The night's HRV band in the words: against the user's own baseline
    /// once there is one, by age and sex before that. With the baseline's
    /// spread known it is the score's own band (`tonightBand`), so the words
    /// never call a night below the baseline that the score does not mark
    /// down; without it, the ratio bands.
    ///
    /// The population band alone would read a 35-year-old whose normal is
    /// 22 ms "Your HRV is low… your parasympathetic system is suppressed",
    /// and a fall from 90 to 42 ms as fine.
    var hrvCategory: RMSSDCategory {
        guard let baseline = canonicalBaselineRMSSD, baseline > 0 else { return ageAdjustedInterpretation.category }
        if let sd = canonicalBaselineLnSD,
           let category = Self.personalCategory(rmssd: result.timeDomain.rmssd, lnMean: log(baseline), lnSD: sd) {
            return category
        }
        return Self.personalCategory(ratio: result.timeDomain.rmssd / baseline)
    }

    /// The diagnostic score's RMSSD input: the ratio bands against the
    /// baseline once there is one, by age and sex before that. The words read
    /// `hrvCategory`; this keeps the diagnostic score's arithmetic as it is.
    var diagnosticRMSSDCategory: RMSSDCategory {
        guard let baseline = canonicalBaselineRMSSD, baseline > 0 else { return ageAdjustedInterpretation.category }
        return Self.personalCategory(ratio: result.timeDomain.rmssd / baseline)
    }

    /// Tonight's HRV against the score's baseline on the score's own bands
    /// (`RecoveryScoreCalculator.hrvBaselineBand`). Nil without the
    /// baseline's spread, and nil for a reading the score replaced with the
    /// baseline, so nothing here grades a value the score did not use.
    var tonightBand: HRVBaselineBand? {
        guard hrvReplacedByBaseline == nil, let baseline = canonicalBaselineRMSSD, baseline > 0,
              let sd = canonicalBaselineLnSD else { return nil }
        return RecoveryScoreCalculator.hrvBaselineBand(rmssd: result.timeDomain.rmssd, lnMean: log(baseline), lnSD: sd)
    }

    /// Why the score replaced this night's HRV reading with the baseline;
    /// nil when it scored the reading (`HRVReadingSetAside.replacedByBaseline`).
    var hrvReplacedByBaseline: HRVReadingSetAside? {
        HRVReadingSetAside.replacedByBaseline(session.hrvDataQuality, baselineKnown: canonicalBaselineRMSSD != nil)
    }

    /// The score's own band as a category: above is excellent, within good,
    /// below fair, and below `HRVBaselineBands.wellBelowZ` low. Nil without a
    /// positive reading and spread.
    static func personalCategory(rmssd: Double, lnMean: Double, lnSD: Double) -> RMSSDCategory? {
        guard let z = RecoveryScoreCalculator.hrvBaselineZ(rmssd: rmssd, lnMean: lnMean, lnSD: lnSD),
              let band = RecoveryScoreCalculator.hrvBaselineBand(z: z) else { return nil }
        switch band {
        case .above: return .excellent
        case .within: return .good
        case .below: return z >= RecoveryScoreConstants.HRVBaselineBands.wellBelowZ ? .fair : .low
        }
    }

    /// Against the score's baseline: the score's own bands, the ratio bands
    /// when its spread is not positive. Nil without a baseline. The tier the
    /// morning HRV card, the HRV analysis screen and the PDF hero show.
    static func personalCategory(rmssd: Double, stats: BaselineTracker.RecoveryBaselineStats?) -> RMSSDCategory? {
        guard let stats else { return nil }
        let baseline = exp(stats.lnRmssdMean)
        guard baseline > 0 else { return nil }
        return personalCategory(rmssd: rmssd, lnMean: stats.lnRmssdMean, lnSD: stats.lnRmssdSD)
            ?? personalCategory(ratio: rmssd / baseline)
    }

    /// Bands on the ratio to the baseline, on the readiness score's cut
    /// points: within 15% is the user's normal.
    static func personalCategory(ratio: Double) -> RMSSDCategory {
        let c = StressNormativeConstants.self
        if ratio >= c.rmssdRatioOptimalHigh { return .excellent }
        if ratio >= c.rmssdRatioOptimalLow { return .good }
        if ratio >= c.rmssdRatioAcceptableLow { return .fair }
        if ratio >= c.rmssdRatioExtremeLow { return .reduced }
        return .low
    }

    // MARK: - Diagnostic Score

    /// Diagnostic-score point weights. The THRESHOLDS are
    /// named (`HRVThresholds.*` / `StressNormativeConstants.*`);
    /// the points awarded at each band live here rather than inline
    /// so the weighting is auditable at a glance.
    private enum DiagnosticPoints {
        static let base = 50.0
        // RMSSD category (personal once a baseline exists, else age-adjusted)
        static let rmssdExcellent = 40.0, rmssdGood = 30.0, rmssdFair = 20.0,
                   rmssdReduced = 10.0, rmssdLow = -10.0
        // Stress index bands (low → very high)
        static let stressLow = 20.0, stressNormal = 15.0, stressElevated = 10.0,
                   stressHigh = 0.0, stressVeryHigh = -15.0
        // LF/HF ratio bands
        static let lfHfOptimal = 20.0, lfHfParasympathetic = 15.0,
                   lfHfModerate = 5.0, lfHfSympathetic = -10.0
        // DFA α1 bands
        static let dfaOptimal = 20.0
        // ANS balance bands
        static let ansStrongParasympathetic = 15.0, ansBalanced = 10.0,
                   ansMildSympathetic = -5.0, ansSympathetic = -15.0
    }

    func computeDiagnosticScore() -> Double {
        var score = DiagnosticPoints.base
        score += Self.rmssdPoints(diagnosticRMSSDCategory)
        score += Self.stressIndexPoints(result.ansMetrics?.stressIndex)
        score += Self.lfHfPoints(result.frequencyDomain?.lfHfRatio)
        if let dfa = result.nonlinear.dfaAlpha1,
           dfa >= HRVThresholds.dfaAlpha1OptimalLower, dfa <= HRVThresholds.dfaAlpha1OptimalUpper {
            score += DiagnosticPoints.dfaOptimal
        }
        score += Self.ansBalancePoints(sns: result.ansMetrics?.snsIndex, pns: result.ansMetrics?.pnsIndex)
        return min(100, max(0, score))
    }

    /// Points for the RMSSD category: personal (against the user's own
    /// baseline) once one exists, age-adjusted before that.
    private static func rmssdPoints(_ category: RMSSDCategory) -> Double {
        switch category {
        case .excellent: DiagnosticPoints.rmssdExcellent
        case .good: DiagnosticPoints.rmssdGood
        case .fair: DiagnosticPoints.rmssdFair
        case .reduced: DiagnosticPoints.rmssdReduced
        case .low: DiagnosticPoints.rmssdLow
        }
    }

    /// Penalizes sympathetic dominance. Positive balance = parasympathetic.
    private static func ansBalancePoints(sns: Double?, pns: Double?) -> Double {
        guard let sns, let pns else { return 0 }
        let balance = pns - sns
        if balance >= StressNormativeConstants.ansBalanceStrongParasympathetic {
            return DiagnosticPoints.ansStrongParasympathetic
        }
        if balance >= 0 { return DiagnosticPoints.ansBalanced }
        if balance >= StressNormativeConstants.ansBalanceMildSympathetic {
            return DiagnosticPoints.ansMildSympathetic
        }
        return DiagnosticPoints.ansSympathetic
    }

    // MARK: - Headline Title and Icon

    /// The Recovery Score (0-100) the headline speaks for: the session's
    /// frozen breakdown, else its stored 0-10 score. Nil for a reading that
    /// carries no recovery score.
    var compositeHeadlineScore: Double? {
        session.scoreBreakdown?.compositeScore ?? session.recoveryScore.map { $0 * 10 }
    }

    /// The headline speaks the Recovery Score's own verdict, so the summary
    /// title, the PDF card and the assistant never disagree with the ring. A
    /// reading without a recovery score falls back to the diagnostic score on
    /// the same ladder.
    var headlineScore: Double {
        compositeHeadlineScore ?? diagnosticScore
    }

    var headlineVerdict: ScoreVerdict { ScoreVerdict(score: headlineScore) }

    var analysisTitle: String { NarrativeLanguage.isEnglish ? headlineVerdict.word : headlineVerdict.localizedWord }

    var diagnosticIcon: String { headlineVerdict.glyphName }

    // MARK: - Diagnostic Explanation

    /// No training-load sentence: it said low activity lowered the score, and
    /// load is not part of the score. A reading the score replaced with the
    /// baseline is not graded: the explanation says what happened to it.
    var analysisExplanation: String {
        if let reason = hrvReplacedByBaseline { return ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true) }
        let inputs = explanationInputs
        switch hrvCategory {
        case .low: return ExplanationCopy.low(inputs)
        case .reduced: return ExplanationCopy.reduced(inputs)
        case .excellent: return ExplanationCopy.excellent(inputs)
        case .good: return ExplanationCopy.good(inputs)
        case .fair: return ExplanationCopy.fair(inputs)
        }
    }

    /// Everything the per-category builders read, gathered once.
    private var explanationInputs: ExplanationCopy.Inputs {
        let sleepFormatted = NarrativeLanguage.hoursMinutes(sleep.totalSleepMinutes)
        return ExplanationCopy.Inputs(
            rmssd: NarrativeLanguage.number(result.timeDomain.rmssd),
            stress: result.ansMetrics?.stressIndex,
            lfhf: result.frequencyDomain?.lfHfRatio,
            dfa: result.nonlinear.dfaAlpha1,
            // The age note only belongs to the population band.
            ageNote: canonicalBaselineRMSSD == nil ? populationAgePhrase.map { " (\($0))" } ?? "" : "",
            isShortSleep: sleep.isShortSleep,
            isGoodSleep: sleep.isGoodSleep,
            isFragmented: sleep.isFragmented,
            isConsolidated: result.isConsolidated ?? false,
            awakeMinutes: NarrativeLanguage.integer(sleep.awakeMinutes),
            sleepFormatted: sleepFormatted,
            sleepContext: sleepContextNote(sleepFormatted: sleepFormatted)
        )
    }

    /// The age band's phrase, mid-sentence; nil when no age was given.
    var populationAgePhrase: String? {
        let interpretation = ageAdjustedInterpretation
        guard interpretation.ageContext != nil else { return nil }
        return ExplanationCopy.agePhrase(interpretation.category)
    }

    /// The one sleep sentence appended to most category explanations — nil
    /// when no sleep was recorded, or when it was neither short nor fragmented
    /// nor inefficient.
    private func sleepContextNote(sleepFormatted: String) -> String? {
        guard sleep.totalSleepMinutes > 0 else { return nil }
        if sleep.isShortSleep {
            return String(localized: "Your short sleep (\(sleepFormatted)) is likely a major contributor.", bundle: NarrativeLanguage.bundle)
        }
        if sleep.isFragmented {
            let awake = NarrativeLanguage.integer(sleep.awakeMinutes)
            return String(localized: "Fragmented sleep (\(awake) min awake) may be reducing recovery quality.", bundle: NarrativeLanguage.bundle)
        }
        guard let efficiency = sleep.sleepEfficiency, efficiency < HRVThresholds.sleepEfficiencyLow else { return nil }
        let percent = NarrativeLanguage.integer(Int(efficiency.rounded()))
        return String(localized: "Low sleep efficiency (\(percent)%) limits restorative recovery.", bundle: NarrativeLanguage.bundle)
    }

    /// A good reading suppresses the negative causes. RMSSD is judged the way
    /// `hrvCategory` judges it: against the user's own baseline once there is
    /// one (at or above the "good" ratio), by the absolute cut before that.
    /// So a low-baseline user's normal night gets no negative causes, and a
    /// fall from 90 to 42 ms is not "good".
    private func isGoodReading(rmssd: Double) -> Bool {
        isGoodRMSSD(rmssd) && otherMarkersAreSettled
    }

    /// Stress index, LF/HF and DFA α1 were all measured and none is raised.
    /// A missing marker is not evidence the night was fine, so a reading
    /// without one never counts as good or excellent and keeps its negative
    /// causes.
    private var otherMarkersAreSettled: Bool {
        guard let stress = result.ansMetrics?.stressIndex,
              let lfhf = result.frequencyDomain?.lfHfRatio,
              let dfa = result.nonlinear.dfaAlpha1 else { return false }
        return stress < HRVThresholds.stressIndexElevated
            && lfhf < HRVThresholds.lfHfMildSympathetic && dfa < HRVThresholds.dfaAlpha1Fatigue
    }

    /// Ratios to the recent average the narrative treats as notable.
    private enum RecentAverageRatio {
        /// Tonight's RMSSD this far over the average reads as an excellent
        /// night for the causes (positive causes only).
        static let excellentReading = 1.15
        /// The sleep lines' "excellent HRV" against the average.
        static let excellentHRV = 1.1
        /// Within 5% under the average still counts as good HRV.
        static let goodHRV = 0.95
    }

    /// Tonight's sleep this many percent off the recent average is news.
    private static let notableSleepChangePercent = 25.0

    /// At or above the baseline: the score's own band once its spread is
    /// known, the "good" ratio before that, the absolute cut with no baseline.
    private func isGoodRMSSD(_ rmssd: Double) -> Bool {
        if let band = tonightBand { return band != .below }
        guard let baseline = canonicalBaselineRMSSD, baseline > 0 else { return rmssd >= HRVThresholds.rmssdModerate }
        return rmssd >= baseline * StressNormativeConstants.rmssdRatioOptimalLow
    }

    // MARK: - Probable Causes

    /// None for a reading the score replaced with the baseline: the cause
    /// rules explain the reading's HRV, which the score did not use.
    var probableCauses: [ProbableCause] {
        guard hrvReplacedByBaseline == nil else { return [] }
        return CauseDetector().detectCauses(in: causeContext, limit: 3).map { $0.toProbableCause() }
    }

    /// The cause rules take every marker as a number, so a missing one goes in
    /// at a resting value no rule fires on by itself (stress 150, LF/HF 1.0,
    /// DFA α1 1.0); pNN50 goes in as nil when it is an estimate, and the one
    /// rule that reads it then stays quiet. Good and excellent are decided
    /// from the real markers: either one returns only the positive causes,
    /// so both need every other marker measured and settled, not RMSSD alone.
    private var causeContext: CauseDetectionContext {
        let rmssd = result.timeDomain.rmssd
        let isExcellent = tonightBand.map { $0 == .above }
            ?? (stats.hasData && rmssd > stats.avgRMSSD * RecentAverageRatio.excellentReading)
        return CauseDetectionContext(
            rmssd: rmssd,
            stressIndex: result.ansMetrics?.stressIndex ?? 150,
            lfHfRatio: result.frequencyDomain?.lfHfRatio ?? 1.0,
            dfaAlpha1: result.nonlinear.dfaAlpha1 ?? 1.0,
            pnn50: result.measuredPNN50,
            isGoodReading: isGoodReading(rmssd: rmssd),
            isExcellentReading: isExcellent && otherMarkersAreSettled,
            selectedTags: selectedTags,
            trendStats: stats,
            sleepInput: sleep,
            sleepTrend: sleepTrend,
            session: session,
            recentSessions: recentSessions
        )
    }

    // MARK: - Key Findings

    var keyFindings: [String] {
        var findings: [String] = []

        findings.append(contentsOf: trendAndBaselineFindings)
        findings.append(contentsOf: ageAdjustedFindings(existingFindings: findings))
        findings.append(contentsOf: stressFindings)
        findings.append(contentsOf: ansBalanceFindings)
        findings.append(contentsOf: heartRhythmFindings)
        findings.append(contentsOf: windowQualityFindings)
        findings.append(contentsOf: beatVariationFindings)
        findings.append(contentsOf: sleepFindings)
        findings.append(contentsOf: sleepTrendFindings(isGoodHRV: isGoodHRV))
        findings.append(contentsOf: trainingLoadFindings)

        return findings
    }

    /// Good HRV for the sleep lines: at or above the baseline on the score's
    /// own band once its spread is known; before that good the way
    /// `isGoodRMSSD` judges it, or within 5% under the recent average. Never
    /// for a reading the score replaced with the baseline.
    private var isGoodHRV: Bool {
        guard hrvReplacedByBaseline == nil else { return false }
        if let band = tonightBand { return band != .below }
        let rmssd = result.timeDomain.rmssd
        return isGoodRMSSD(rmssd) || (stats.hasData && rmssd >= stats.avgRMSSD * RecentAverageRatio.goodHRV)
    }

    /// Above the baseline for the sleep lines: the score's own band once its
    /// spread is known, else 10% over the recent average. Never for a reading
    /// the score replaced with the baseline.
    private var isExcellentHRV: Bool {
        guard hrvReplacedByBaseline == nil else { return false }
        if let band = tonightBand { return band == .above }
        return stats.hasData && result.timeDomain.rmssd > stats.avgRMSSD * RecentAverageRatio.excellentHRV
    }

    // MARK: - Shared trend judgements
    //
    // The key findings and the trend insight word the same four judgements
    // for two surfaces. Each band is decided once here, so the two lists can
    // differ in wording but never in verdict.

    /// Where tonight's RMSSD sits against the recent average.
    enum AverageBand {
        case wellAbove, above, consistent, below, wellBelow
    }

    /// Tonight's band for the two surfaces: with the baseline's spread known,
    /// above, within or below is the score's own band (`tonightBand`) and the
    /// percent only sets how strong the wording is; without it, the
    /// fixed-percentage bands (`averageBand`).
    func tonightAverageBand(_ percent: Double) -> AverageBand? {
        guard let band = tonightBand else { return Self.averageBand(percent) }
        let significant = HRVThresholds.trendSignificantChange
        switch band {
        case .above: return percent > significant ? .wellAbove : .above
        case .within: return .consistent
        case .below: return percent < -significant ? .wellBelow : .below
        }
    }

    /// Nil exactly on a moderate-change edge, where neither surface speaks.
    static func averageBand(_ percent: Double) -> AverageBand? {
        if percent > HRVThresholds.trendSignificantChange { return .wellAbove }
        if percent > HRVThresholds.trendModerateChange { return .above }
        if percent < -HRVThresholds.trendSignificantChange { return .wellBelow }
        if percent < -HRVThresholds.trendModerateChange { return .below }
        return abs(percent) < HRVThresholds.trendModerateChange ? .consistent : nil
    }

    /// Which side of a reference a difference falls, once past `threshold`.
    enum Deviation {
        case above, below
    }

    static func deviation(_ difference: Double, beyond threshold: Double) -> Deviation? {
        if difference > threshold { return .above }
        if difference < -threshold { return .below }
        return nil
    }

    /// Percent off the 5-night personal baseline. Nil when the canonical
    /// scoring baseline is present: `avgRMSSD` already is that baseline, and
    /// a second, differently computed one could contradict it in one list.
    func personalBaselinePercent(rmssd: Double) -> Double? {
        guard canonicalBaselineRMSSD == nil, let baseline = stats.baselineRMSSD, baseline > 0 else { return nil }
        return ((rmssd - baseline) / baseline) * 100
    }

    // MARK: - Key Findings Sub-Methods

    /// For a reading the score replaced with the baseline, what happened to
    /// it in place of the lines that grade its HRV and heart rate.
    var trendAndBaselineFindings: [String] {
        if let reason = hrvReplacedByBaseline {
            return [ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true)] + sevenDayTrendFindings
        }
        guard stats.hasData else { return [] }
        let rmssd = result.timeDomain.rmssd
        let rmssdPct = ((rmssd - stats.avgRMSSD) / stats.avgRMSSD) * 100
        return recentAverageFindings(rmssdPct: rmssdPct)
            + personalBaselineFindings(rmssd: rmssd)
            + sevenDayTrendFindings
            + restingHRFindings
    }

    /// A rise well above the average is not called excellent recovery: a
    /// one-off jump that large can also follow heavy training
    /// (parasympathetic saturation, Plews 2012). Same sentence as the
    /// Morning Results trend card.
    private func recentAverageFindings(rmssdPct: Double) -> [String] {
        let (avg, pct) = (NarrativeLanguage.number(stats.avgRMSSD), NarrativeLanguage.number(rmssdPct))
        switch tonightAverageBand(rmssdPct) {
        case .wellAbove?:
            return [String(localized: "Your HRV is well above your average of \(avg)ms (+\(pct)%). Read a jump this large alongside how you feel and your recent training.", bundle: NarrativeLanguage.bundle)]
        case .above?:
            return [String(localized: "HRV is above your recent baseline of \(avg)ms (+\(pct)%) — good recovery", bundle: NarrativeLanguage.bundle)]
        case .wellBelow?:
            return [String(localized: "HRV is significantly below your recent baseline of \(avg)ms (\(pct)%)", bundle: NarrativeLanguage.bundle)]
        case .below?:
            return [String(localized: "HRV is below your recent baseline of \(avg)ms (\(pct)%) — below your usual range", bundle: NarrativeLanguage.bundle)]
        case .consistent?, nil:
            return []
        }
    }

    /// The 5-night "personal baseline" line, only when there is no canonical
    /// scoring baseline (`personalBaselinePercent`).
    private func personalBaselineFindings(rmssd: Double) -> [String] {
        guard let baselineDiff = personalBaselinePercent(rmssd: rmssd) else { return [] }
        let pct = NarrativeLanguage.number(abs(baselineDiff))
        switch Self.deviation(baselineDiff, beyond: HRVThresholds.baselineAboveThreshold) {
        case .above?: return [String(localized: "You're \(pct)% above your personal baseline — you're in great shape", bundle: NarrativeLanguage.bundle)]
        case .below?: return [String(localized: "You're \(pct)% below your personal baseline", bundle: NarrativeLanguage.bundle)]
        case nil: return []
        }
    }

    /// `trend7Day` is present only when the shared trend verdict
    /// (`TrendVerdict`) calls the week rising or falling, so its sign is the
    /// verdict's direction.
    private var sevenDayTrendFindings: [String] {
        guard let trend = stats.trend7Day else { return [] }
        let pct = NarrativeLanguage.number(trend)
        switch Self.deviation(trend, beyond: 0) {
        case .above?: return [String(localized: "Your 7-day HRV trend is improving (+\(pct)%) — keep doing what you're doing!", bundle: NarrativeLanguage.bundle)]
        case .below?: return [String(localized: "Your 7-day HRV trend shows a decline (\(pct)%)", bundle: NarrativeLanguage.bundle)]
        case nil: return []
        }
    }

    private var restingHRFindings: [String] {
        let hrDiff = result.timeDomain.meanHR - stats.avgHR
        let bpm = NarrativeLanguage.number(abs(hrDiff))
        switch Self.deviation(hrDiff, beyond: HRVThresholds.hrElevationThreshold) {
        case .above?: return [String(localized: "Resting HR is elevated (+\(bpm) bpm vs average) — possible stress or incomplete recovery", bundle: NarrativeLanguage.bundle)]
        case .below?: return [String(localized: "Resting HR is lower than average (\(bpm) bpm) — good cardiovascular state", bundle: NarrativeLanguage.bundle)]
        case nil: return []
        }
    }

    /// The HRV band line shown when no trend finding fired. It reads
    /// `hrvCategory`, as the explanation does, so the two never disagree; the
    /// population age note only accompanies the population band.
    func ageAdjustedFindings(existingFindings: [String]) -> [String] {
        let agePhrase = canonicalBaselineRMSSD == nil ? populationAgePhrase : nil
        guard existingFindings.isEmpty else {
            return agePhrase.map { [String(localized: "This reading is \($0)", bundle: NarrativeLanguage.bundle)] } ?? []
        }
        let value = NarrativeLanguage.number(result.timeDomain.rmssd)
        let suffix = agePhrase.map { " — \($0)" } ?? ""
        switch hrvCategory {
        case .excellent: return [String(localized: "HRV is excellent at \(value)ms\(suffix)", bundle: NarrativeLanguage.bundle)]
        case .good: return [String(localized: "HRV is good at \(value)ms\(suffix)", bundle: NarrativeLanguage.bundle)]
        case .fair: return [String(localized: "HRV is fair at \(value)ms\(suffix)", bundle: NarrativeLanguage.bundle)]
        case .reduced: return [String(localized: "HRV is reduced at \(value)ms\(suffix)", bundle: NarrativeLanguage.bundle)]
        case .low: return [String(localized: "HRV is low at \(value)ms\(suffix)", bundle: NarrativeLanguage.bundle)]
        }
    }

    var stressFindings: [String] {
        guard let s = result.ansMetrics?.stressIndex else { return [] }
        let value = NarrativeLanguage.integer(Int(s.rounded()))
        if s > HRVThresholds.stressIndexHigh {
            return [String(localized: "Stress index is high (\(value)) - significant physiological load", bundle: NarrativeLanguage.bundle)]
        } else if s > HRVThresholds.stressIndexNormal {
            return [String(localized: "Stress index is elevated (\(value)) - moderate strain present", bundle: NarrativeLanguage.bundle)]
        } else if s > HRVThresholds.stressIndexVeryLow {
            return [String(localized: "Stress index is normal (\(value)) - within typical resting range", bundle: NarrativeLanguage.bundle)]
        } else {
            return [String(localized: "Stress index is low (\(value)) - very relaxed state", bundle: NarrativeLanguage.bundle)]
        }
    }

    /// LF/HF findings.
    ///
    /// These lines must not read like "Your nervous system is in
    /// fight-or-flight mode", "Your body is in deep rest mode" or "Your
    /// nervous system is well balanced". All three are autonomic-state
    /// verdicts read off a single LF/HF value, which is the specific
    /// interpretation Billman 2013 dismantled ("The LF/HF ratio does not
    /// accurately measure cardiac sympatho-vagal balance") — and which the
    /// app's own Help Center cites him to reject. The findings report where
    /// the ratio sits instead of what it proves about the reader.
    var ansBalanceFindings: [String] {
        let rmssd = result.timeDomain.rmssd
        // An estimated pNN50 is no evidence of strong vagal tone.
        let pnn50 = result.measuredPNN50 ?? 0
        let hasStrongVagalTone = pnn50 > HRVThresholds.pnn50Moderate && rmssd >= HRVThresholds.rmssdModerate
        guard let ratio = result.frequencyDomain?.lfHfRatio else { return [] }
        if ratio > HRVThresholds.lfHfSympatheticDominance {
            if hasStrongVagalTone {
                return [String(localized: "Your LF/HF ratio is high, but your other markers are strong — this is common sleep-stage variation", bundle: NarrativeLanguage.bundle)]
            } else {
                return [String(localized: "Your LF/HF ratio is above its usual resting range — deep breathing or a gentle walk may help you wind down", bundle: NarrativeLanguage.bundle)]
            }
        } else if ratio < HRVThresholds.lfHfParasympatheticDominance {
            return [String(localized: "Your LF/HF ratio is low, the pattern typical of settled rest", bundle: NarrativeLanguage.bundle)]
        } else if ratio >= HRVThresholds.lfHfBalancedLower, ratio <= HRVThresholds.lfHfBalancedUpper {
            return [String(localized: "Your LF/HF ratio sits in its usual resting range", bundle: NarrativeLanguage.bundle)]
        }
        return []
    }

    var heartRhythmFindings: [String] {
        let rmssd = result.timeDomain.rmssd
        // An estimated pNN50 is no evidence of strong vagal tone.
        let pnn50 = result.measuredPNN50 ?? 0
        let hasStrongVagalTone = pnn50 > HRVThresholds.pnn50Moderate && rmssd >= HRVThresholds.rmssdModerate
        guard let alpha = result.nonlinear.dfaAlpha1 else { return [] }
        if alpha > HRVThresholds.dfaAlpha1ClearlyElevated {
            return [String(localized: "DFA α1 was well above the app's reference range last night", bundle: NarrativeLanguage.bundle)]
        } else if alpha > HRVThresholds.dfaAlpha1Fatigue {
            if hasStrongVagalTone {
                return [String(localized: "Heart rhythm patterns are within normal variation", bundle: NarrativeLanguage.bundle)]
            } else {
                return [String(localized: "DFA α1 was above the app's reference range last night", bundle: NarrativeLanguage.bundle)]
            }
        } else if alpha >= HRVThresholds.dfaAlpha1OptimalLower, alpha <= HRVThresholds.dfaAlpha1OptimalUpper {
            return [String(localized: "DFA α1 was within the app's reference range last night", bundle: NarrativeLanguage.bundle)]
        } else if alpha < HRVThresholds.dfaAlpha1OptimalLower, alpha >= HRVThresholds.dfaAlpha1FlexibleLower {
            return [String(localized: "DFA α1 was below the app's reference range last night", bundle: NarrativeLanguage.bundle)]
        }
        return []
    }

    var windowQualityFindings: [String] {
        let isOrganized = result.isOrganizedRecovery ?? true
        guard !isOrganized else { return [] }
        let dfa = result.nonlinear.dfaAlpha1
        if let alpha = dfa {
            if alpha < HRVThresholds.dfaAlpha1Disorganized {
                return [String(localized: "Your body didn't settle into a steady recovery pattern overnight. The score reflects your recovery capacity, but you may not be fully ready for heavy demands.", bundle: NarrativeLanguage.bundle)]
            } else if alpha > HRVThresholds.dfaAlpha1HighVariability {
                return [String(localized: "Signs of fatigue in your heart rhythm. The score shows what your body can handle, but take it easier than usual.", bundle: NarrativeLanguage.bundle)]
            } else {
                return [String(localized: "Your recovery wasn't fully consolidated overnight. The score may be slightly optimistic — listen to your body.", bundle: NarrativeLanguage.bundle)]
            }
        } else {
            return [String(localized: "No deep recovery window was detected overnight. The score reflects your capacity, but real-world readiness may be lower.", bundle: NarrativeLanguage.bundle)]
        }
    }

    /// None when pNN50 is an estimate: there is no beat-to-beat variation to read.
    var beatVariationFindings: [String] {
        guard let pnn50 = result.measuredPNN50 else { return [] }
        if pnn50 < HRVThresholds.pnn50VeryLow {
            return [String(localized: "Very low beat-to-beat variation — your nervous system recovery signals are weak", bundle: NarrativeLanguage.bundle)]
        } else if pnn50 > HRVThresholds.pnn50Strong {
            return [String(localized: "Strong beat-to-beat variation — your body is recovering well", bundle: NarrativeLanguage.bundle)]
        }
        return []
    }

    var sleepFindings: [String] {
        guard sleep.totalSleepMinutes > 0 else { return [] }
        return sleepDurationFindings + sleepEfficiencyFindings
    }

    /// Each line sets the night's sleep against its HRV, so a reading the
    /// score replaced with the baseline gets none.
    private var sleepDurationFindings: [String] {
        guard hrvReplacedByBaseline == nil else { return [] }
        let hours = NarrativeLanguage.number(Double(sleep.totalSleepMinutes) / 60.0, decimals: 1)
        if sleep.totalSleepMinutes < HRVThresholds.sleepShortMinutes {
            if isExcellentHRV {
                return [String(localized: "Remarkable: Excellent HRV despite only \(hours)h sleep — your recovery capacity is impressive", bundle: NarrativeLanguage.bundle)]
            } else if isGoodHRV {
                return [String(localized: "Solid HRV despite \(hours)h sleep — you're handling the short night well", bundle: NarrativeLanguage.bundle)]
            }
            return [String(localized: "Short sleep (\(hours)h) — likely a major factor in reduced HRV", bundle: NarrativeLanguage.bundle)]
        } else if sleep.totalSleepMinutes >= HRVThresholds.sleepMinimumMinutes, isExcellentHRV {
            return [String(localized: "Great combo: \(hours)h sleep + HRV above your usual range", bundle: NarrativeLanguage.bundle)]
        }
        return []
    }

    private var sleepEfficiencyFindings: [String] {
        guard let efficiency = sleep.sleepEfficiency else { return [] }
        let percent = NarrativeLanguage.integer(Int(efficiency.rounded()))
        if efficiency >= HRVThresholds.sleepEfficiencyExcellent {
            return [String(localized: "Sleep efficiency \(percent)% — nearly uninterrupted rest", bundle: NarrativeLanguage.bundle)]
        } else if efficiency < HRVThresholds.sleepEfficiencyLow, sleep.inBedMinutes > HRVThresholds.sleepVeryShortMinutes {
            let awake = NarrativeLanguage.integer(sleep.awakeMinutes)
            return [String(localized: "Low sleep efficiency (\(percent)%) — \(awake) min awake during the night", bundle: NarrativeLanguage.bundle)]
        }
        return []
    }

    func sleepTrendFindings(isGoodHRV: Bool) -> [String] {
        guard sleep.totalSleepMinutes > 0,
              let trends = sleepTrend, trends.nightsAnalyzed >= 3 else { return [] }
        var findings = trendDirectionFindings(trends, isGoodHRV: isGoodHRV)
        let sleepDiffPercent = trends.averageSleepMinutes > 0
            ? ((Double(sleep.totalSleepMinutes) - trends.averageSleepMinutes) / trends.averageSleepMinutes) * 100
            : 0
        findings += tonightVsAverageFindings(sleepDiffPercent, avgHours: trends.averageSleepMinutes / 60.0)
        return findings
    }

    /// What the multi-night direction says on its own.
    private func trendDirectionFindings(_ trends: AnalysisSleepTrendInput, isGoodHRV: Bool) -> [String] {
        let avgHours = trends.averageSleepMinutes / 60.0
        let avg = NarrativeLanguage.number(avgHours, decimals: 1)
        switch trends.trend {
        case .declining:
            return [String(localized: "Sleep trending down over past \(trends.nightsAnalyzed) nights (avg \(avg)h) — watch for cumulative fatigue", bundle: NarrativeLanguage.bundle)]
        case .improving:
            return isGoodHRV ? [String(localized: "Sleep improving over past week — your body is responding positively", bundle: NarrativeLanguage.bundle)] : []
        case .stable:
            return avgHours >= 7 && isGoodHRV ? [String(localized: "Consistent \(avg)h average sleep supporting steady HRV", bundle: NarrativeLanguage.bundle)] : []
        case .insufficient:
            return []
        }
    }

    /// Called out only when tonight is well off the recent average — a small
    /// nightly wobble is not news.
    private func tonightVsAverageFindings(_ sleepDiffPercent: Double, avgHours: Double) -> [String] {
        guard abs(sleepDiffPercent) > Self.notableSleepChangePercent else { return [] }
        let tonight = NarrativeLanguage.number(Double(sleep.totalSleepMinutes) / 60.0, decimals: 1)
        let pct = NarrativeLanguage.integer(Int(abs(sleepDiffPercent).rounded()))
        if sleepDiffPercent > Self.notableSleepChangePercent {
            return [String(localized: "Tonight's \(tonight)h is \(pct)% above your recent average", bundle: NarrativeLanguage.bundle)]
        }
        let avg = NarrativeLanguage.number(avgHours, decimals: 1)
        return [String(localized: "Tonight's \(tonight)h is \(pct)% below your \(avg)h average", bundle: NarrativeLanguage.bundle)]
    }

    /// Descriptive load-range copy — no "overreaching" / "spike" framing.
    /// Training load does not feed the recovery score, so these findings
    /// appear in the Surface 2 / Load context, not as a score-penalty
    /// explanation. They read `loadReading`, the source the push gate reads,
    /// and the ratio only once the chronic load qualifies it, so a finding
    /// never contradicts the steps' load advice.
    var trainingLoadFindings: [String] {
        guard let load = loadReading else { return [] }
        if let acr = load.qualifiedACWR {
            if acr < TrainingConstants.ACR.detraining {
                return [String(localized: "Recent training is below your usual range — regular activity helps maintain fitness", bundle: NarrativeLanguage.bundle)]
            } else if acr > TrainingConstants.ACR.overreaching {
                return [String(localized: "Recent training jumped sharply vs your usual range — an easier session helps you absorb the work", bundle: NarrativeLanguage.bundle)]
            } else if acr > TrainingConstants.ACR.building {
                return [String(localized: "Recent training is above your usual range — listen to your body for signs of accumulated fatigue", bundle: NarrativeLanguage.bundle)]
            }
        } else if load.isVeryLowActivity {
            return [String(localized: "Very low activity level — even light exercise like walking helps maintain fitness", bundle: NarrativeLanguage.bundle)]
        }
        return []
    }

    /// The training load the findings and the load steps describe: the live
    /// snapshot when the caller captured one, the session's frozen context
    /// otherwise — the preference `TrainingAdviceGate.Load.preferring` gives
    /// the push gate.
    struct LoadReading {
        let acwr: Double?
        let ctl: Double
        let atl: Double

        /// The acute:chronic ratio, only once the chronic load reaches the
        /// level at which the gate trusts it; below that one walk swings it.
        var qualifiedACWR: Double? {
            guard let acwr, acwr.isFinite, ctl >= RecoveryScoreConstants.Readiness.ctlThreshold else { return nil }
            return acwr
        }

        var isVeryLowActivity: Bool {
            ctl < RecoveryScoreConstants.Readiness.ctlThreshold && atl < RecoveryScoreConstants.Readiness.ctlThreshold
        }
    }

    var loadReading: LoadReading? {
        if let live = liveLoadSnapshot { return LoadReading(acwr: live.acwr, ctl: live.ctl, atl: live.atl) }
        guard let frozen = trainingContext ?? result.trainingContext else { return nil }
        return LoadReading(acwr: frozen.acuteChronicRatio, ctl: frozen.ctl, atl: frozen.atl)
    }

    // MARK: - Trend Insight

    var trendInsight: String {
        guard stats.hasData else { return String(localized: "Record more sessions to see trends.", bundle: NarrativeLanguage.bundle) }
        let currentRMSSD = result.timeDomain.rmssd
        let rmssdPct = ((currentRMSSD - stats.avgRMSSD) / stats.avgRMSSD) * 100
        var insights = tonightHRVInsights(currentRMSSD: currentRMSSD, rmssdPct: rmssdPct)
            + stressInsights
            + sevenDayTrendInsights
        if stats.sessionCount < 7 {
            insights.append(String(localized: "With \(stats.sessionCount) sessions recorded, trends will become more accurate over time.", bundle: NarrativeLanguage.bundle))
        }
        return insights.joined(separator: " ")
    }

    /// The insight lines on tonight's HRV and heart rate; for a reading the
    /// score replaced with the baseline, what happened to it instead.
    private func tonightHRVInsights(currentRMSSD: Double, rmssdPct: Double) -> [String] {
        if let reason = hrvReplacedByBaseline { return [ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true)] }
        return rmssdAverageInsights(rmssdPct: rmssdPct) + rmssdBaselineInsights(currentRMSSD: currentRMSSD) + restingHRInsights
    }

    /// The same bands as `recentAverageFindings`, and the same reading of a
    /// rise well above the average: context, not "excellent recovery".
    private func rmssdAverageInsights(rmssdPct: Double) -> [String] {
        let (avg, pct) = (NarrativeLanguage.number(stats.avgRMSSD), NarrativeLanguage.number(rmssdPct))
        switch tonightAverageBand(rmssdPct) {
        case .consistent?:
            return [String(localized: "Your HRV is consistent with your recent average (\(avg)ms).", bundle: NarrativeLanguage.bundle)]
        case .wellAbove?:
            return [String(localized: "Your HRV is well above your average of \(avg)ms (+\(pct)%). Read a jump this large alongside how you feel and your recent training.", bundle: NarrativeLanguage.bundle)]
        case .above?:
            return [String(localized: "Your HRV is above your average of \(avg)ms (+\(pct)%), indicating good recovery.", bundle: NarrativeLanguage.bundle)]
        case .wellBelow?:
            return [String(localized: "Your HRV is significantly below your average of \(avg)ms (\(pct)%). Consider taking it easy today.", bundle: NarrativeLanguage.bundle)]
        case .below?:
            return [String(localized: "Your HRV is below your average of \(avg)ms (\(pct)%). Below your usual range.", bundle: NarrativeLanguage.bundle)]
        case nil:
            return []
        }
    }

    /// Same rule as `personalBaselineFindings`: silent when the canonical
    /// baseline is present.
    private func rmssdBaselineInsights(currentRMSSD: Double) -> [String] {
        guard let baselineDiff = personalBaselinePercent(rmssd: currentRMSSD) else { return [] }
        let pct = NarrativeLanguage.number(abs(baselineDiff))
        switch Self.deviation(baselineDiff, beyond: HRVThresholds.baselineAboveThreshold) {
        case .below?: return [String(localized: "This is \(pct)% below your personal baseline.", bundle: NarrativeLanguage.bundle)]
        case .above?: return [String(localized: "This is \(pct)% above your baseline—you're in great shape.", bundle: NarrativeLanguage.bundle)]
        case nil: return []
        }
    }

    private var restingHRInsights: [String] {
        let hrDiff = result.timeDomain.meanHR - stats.avgHR
        switch Self.deviation(hrDiff, beyond: HRVThresholds.hrElevationThreshold) {
        case .above?:
            let bpm = NarrativeLanguage.number(hrDiff)
            return [String(localized: "Resting heart rate is elevated (+\(bpm) bpm), which may indicate stress, dehydration, or incomplete recovery.", bundle: NarrativeLanguage.bundle)]
        case .below?:
            return [String(localized: "Resting heart rate is lower than average, suggesting good cardiovascular fitness or deep rest.", bundle: NarrativeLanguage.bundle)]
        case nil:
            return []
        }
    }

    private var stressInsights: [String] {
        guard let stress = result.ansMetrics?.stressIndex, let avgStress = stats.avgStress,
              stress > avgStress * 1.3, stress > HRVThresholds.stressIndexElevated else { return [] }
        return [String(localized: "Stress markers are elevated compared to your norm. Consider stress management today.", bundle: NarrativeLanguage.bundle)]
    }

    /// `trend7Day` is present only when the shared trend verdict
    /// (`TrendVerdict`) calls the week rising or falling, so its sign is the
    /// verdict's direction.
    private var sevenDayTrendInsights: [String] {
        guard let trend = stats.trend7Day else { return [] }
        let pct = NarrativeLanguage.number(trend)
        switch Self.deviation(trend, beyond: 0) {
        case .above?: return [String(localized: "Your 7-day HRV trend is improving (+\(pct)%)—keep doing what you're doing!", bundle: NarrativeLanguage.bundle)]
        case .below?: return [String(localized: "Your 7-day HRV trend shows a decline (\(pct)%). Consider prioritizing recovery.", bundle: NarrativeLanguage.bundle)]
        case nil: return []
        }
    }

    // MARK: - Diagnostic score bands
    //
    // One function per metric, each returning the points that metric
    // contributes. `computeDiagnosticScore` then reads as a sum of named
    // contributions instead of one long accumulating branch chain.

    /// Baevsky stress index bands: <100 low, <150 normal, <200 elevated,
    /// <300 high, above that very high.
    static func stressIndexPoints(_ stressIndex: Double?) -> Double {
        guard let stress = stressIndex else { return 0 }
        if stress < HRVThresholds.stressIndexLow { return DiagnosticPoints.stressLow }
        if stress < HRVThresholds.stressIndexNormal { return DiagnosticPoints.stressNormal }
        if stress < HRVThresholds.stressIndexElevated { return DiagnosticPoints.stressElevated }
        if stress < HRVThresholds.stressIndexHigh { return DiagnosticPoints.stressHigh }
        return DiagnosticPoints.stressVeryHigh
    }

    /// LF/HF ratio bands, as empirical regions of the ratio — see the note on
    /// `HRVThresholds`'s LF/HF section for why these are not autonomic-state
    /// measurements.
    static func lfHfPoints(_ lfHfRatio: Double?) -> Double {
        guard let ratio = lfHfRatio else { return 0 }
        if ratio >= HRVThresholds.lfHfParasympatheticDominance,
           ratio <= HRVThresholds.lfHfOptimalUpper {
            return DiagnosticPoints.lfHfOptimal
        }
        if ratio < HRVThresholds.lfHfParasympatheticDominance {
            return DiagnosticPoints.lfHfParasympathetic
        }
        if ratio <= HRVThresholds.lfHfModerateSympatheticUpper {
            return DiagnosticPoints.lfHfModerate
        }
        return DiagnosticPoints.lfHfSympathetic
    }

}

// MARK: - Explanation copy

/// The "What This Means" paragraph, one builder per HRV band, in
/// `NarrativeLanguage`. Each joins its sentences with a space.
enum ExplanationCopy {
    /// What the builders read, numbers already formatted. A struct rather
    /// than a dozen parameters: SwiftLint caps a signature at seven.
    /// A marker the night did not produce is nil, and no sentence that
    /// needs it is chosen.
    struct Inputs {
        let rmssd: String
        let stress: Double?
        let lfhf: Double?
        let dfa: Double?
        /// " (below average for your age)", or empty.
        let ageNote: String
        let isShortSleep: Bool
        let isGoodSleep: Bool
        let isFragmented: Bool
        let isConsolidated: Bool
        let awakeMinutes: String
        let sleepFormatted: String
        let sleepContext: String?
    }

    /// The population age band, written to sit mid-sentence.
    static func agePhrase(_ category: RMSSDCategory) -> String {
        switch category {
        case .excellent: String(localized: "well above average for your age", bundle: NarrativeLanguage.bundle)
        case .good: String(localized: "above average for your age", bundle: NarrativeLanguage.bundle)
        case .fair: String(localized: "typical for your age", bundle: NarrativeLanguage.bundle)
        case .reduced: String(localized: "below average for your age", bundle: NarrativeLanguage.bundle)
        case .low: String(localized: "significantly below average for your age", bundle: NarrativeLanguage.bundle)
        }
    }

    static func low(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV is low at \(v.rmssd)ms\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isShortSleep {
            return join(opening, String(localized: "With only \(v.sleepFormatted) of sleep, your body hasn't had adequate time to recover. This is the most likely explanation for your low HRV.", bundle: NarrativeLanguage.bundle))
        }
        let reason = if exceeds(v.stress, HRVThresholds.stressIndexHigh) {
            String(localized: "Combined with high stress markers, this pattern is most often seen after hard training, very short or poor sleep, alcohol, heavy stress or travel, and sometimes at the start of an illness.", bundle: NarrativeLanguage.bundle)
        } else if exceeds(v.lfhf, HRVThresholds.lfHfSympatheticDominance) {
            String(localized: "Your LF/HF ratio is well above its usual resting range too. That pattern turns up with mental or emotional stress, poor sleep quality, alcohol, and sometimes the start of an illness — though the ratio also moves with breathing rate, so read it alongside the rest.",
                bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "This suggests your parasympathetic (rest-and-digest) system is suppressed. Common causes include heavy recent training load, short or poor sleep, alcohol, ongoing stress, and sometimes the start of an illness.", bundle: NarrativeLanguage.bundle)
        }
        return join(opening, reason, v.sleepContext)
    }

    static func reduced(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV is reduced at \(v.rmssd)ms\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isShortSleep {
            return join(opening, String(localized: "Your short sleep duration (\(v.sleepFormatted)) is likely contributing to incomplete recovery.", bundle: NarrativeLanguage.bundle))
        }
        if v.isFragmented {
            return join(opening, String(localized: "Fragmented sleep (\(v.awakeMinutes) min awake) may be preventing deep recovery even with adequate duration.", bundle: NarrativeLanguage.bundle))
        }
        let reason = if exceeds(v.dfa, HRVThresholds.dfaAlpha1Fatigue) {
            String(localized: "The reduced complexity in your heart rhythm suggests fatigue or incomplete recovery from recent demands.", bundle: NarrativeLanguage.bundle)
        } else if exceeds(v.stress, HRVThresholds.stressIndexElevated) {
            String(localized: "Elevated stress markers suggest your body is working harder than usual to maintain balance.", bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "This may reflect accumulated fatigue, short sleep, alcohol, mild dehydration or stress, and occasionally the start of an illness.", bundle: NarrativeLanguage.bundle)
        }
        return join(opening, reason, v.sleepContext)
    }

    /// The closing sentence never reads an autonomic-state verdict ("your
    /// nervous system is well-balanced") off the markers: see
    /// `ansBalanceFindings` for why.
    static func excellent(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV of \(v.rmssd)ms indicates strong vagal tone and excellent recovery capacity\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        let reason = if v.isGoodSleep, !v.isFragmented, v.isConsolidated {
            String(localized: "Quality sleep (\(v.sleepFormatted)) combined with stable, sustained recovery patterns means you're fully ready for demands.", bundle: NarrativeLanguage.bundle)
        } else if v.isShortSleep {
            String(localized: "However, with only \(v.sleepFormatted) of sleep, treat this as capacity rather than a green light.", bundle: NarrativeLanguage.bundle)
        } else if !v.isConsolidated {
            String(localized: "The pattern shows capacity but wasn't sustained long enough to confirm full readiness. Listen to your body.", bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "Your beat-to-beat variation is in a good place relative to your own recent nights.", bundle: NarrativeLanguage.bundle)
        }
        return join(opening, reason)
    }

    /// With neither good nor short sleep, the sleep note (fragmented or
    /// inefficient sleep, if either) is all that follows the opening.
    static func good(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV of \(v.rmssd)ms is good\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isGoodSleep, !v.isFragmented {
            return join(opening, String(localized: "Combined with quality sleep, you're well-positioned for activity today.", bundle: NarrativeLanguage.bundle))
        }
        if v.isShortSleep {
            return join(opening, String(localized: "With better sleep, you could see even stronger recovery.", bundle: NarrativeLanguage.bundle))
        }
        return join(opening, v.sleepContext)
    }

    /// No sentence reads sympathetic activation or balance off LF/HF; the
    /// key findings already say where the ratio sits.
    static func fair(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV of \(v.rmssd)ms is in a moderate range\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isShortSleep {
            return join(opening, String(localized: "With only \(v.sleepFormatted) of sleep, your HRV may improve with better rest.", bundle: NarrativeLanguage.bundle))
        }
        return join(opening, v.sleepContext)
    }

    /// A marker above `threshold`; false when the marker is missing.
    private static func exceeds(_ marker: Double?, _ threshold: Double) -> Bool {
        marker.map { $0 > threshold } ?? false
    }

    private static func join(_ sentences: String?...) -> String {
        sentences.compactMap { $0 }.joined(separator: " ")
    }
}
