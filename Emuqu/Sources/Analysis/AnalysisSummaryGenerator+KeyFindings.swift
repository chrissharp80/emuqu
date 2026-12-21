// The key findings list: trend and baseline, age-adjusted, stress, ANS balance, heart
// rhythm, window quality, sleep and training-load findings.

import Foundation

extension AnalysisSummaryGenerator {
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

    /// Tonight's sleep this many percent off the recent average is news.
    private static let notableSleepChangePercent = 25.0
}
