// The trend insight paragraph: tonight's HRV against the recent average and the
// baseline, resting heart rate, stress and the seven-day trend.

import Foundation

extension AnalysisSummaryGenerator {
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
}
