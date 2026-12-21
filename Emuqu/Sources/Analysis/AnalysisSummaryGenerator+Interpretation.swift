import Foundation

// Age-adjusted interpretation: turning computed trend statistics into
// normative language, the half that carries the literature citations; and the
// shared trend judgements the key findings and the trend insight both word.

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

    /// Ratios to the recent average the narrative treats as notable.
    enum RecentAverageRatio {
        /// Tonight's RMSSD this far over the average reads as an excellent
        /// night for the causes (positive causes only).
        static let excellentReading = 1.15
        /// The sleep lines' "excellent HRV" against the average.
        static let excellentHRV = 1.1
        /// Within 5% under the average still counts as good HRV.
        static let goodHRV = 0.95
    }

    /// At or above the baseline: the score's own band once its spread is
    /// known, the "good" ratio before that, the absolute cut with no baseline.
    func isGoodRMSSD(_ rmssd: Double) -> Bool {
        if let band = tonightBand { return band != .below }
        guard let baseline = canonicalBaselineRMSSD, baseline > 0 else { return rmssd >= HRVThresholds.rmssdModerate }
        return rmssd >= baseline * StressNormativeConstants.rmssdRatioOptimalLow
    }
}
