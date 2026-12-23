// The sleep deep-dive page: duration, architecture and the recent-nights trend.

import Foundation
import PDFKit
import UIKit

extension DeepDiveReportRenderer {
    func drawDeepSleepAnalysis(
        sleep: PDFReportGenerator.SleepData,
        sleepTrend: PDFReportGenerator.SleepTrendData?,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let bundle = LanguageManager.appBundle
        var y = yPosition
        y = drawDeepDiveSectionTitle(String(localized: "Sleep — Complete Analysis", bundle: bundle), yPosition: y, pageRect: pageRect)

        y = drawSleepDurationSection(sleep: sleep, sleepTrend: sleepTrend, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawSleepArchitectureSection(sleep: sleep, sleepTrend: sleepTrend, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawSleepTrendsSection(sleep: sleep, sleepTrend: sleepTrend, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        return y
    }

    private func drawSleepDurationSection(
        sleep: PDFReportGenerator.SleepData,
        sleepTrend _: PDFReportGenerator.SleepTrendData?,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = drawSubsectionHeading(String(localized: "Duration & Efficiency", bundle: bundle), yPosition: yPosition, pageRect: pageRect)
        for metric in sleepDurationRows(sleep: sleep, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    private func drawSleepArchitectureSection(
        sleep: PDFReportGenerator.SleepData,
        sleepTrend _: PDFReportGenerator.SleepTrendData?,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        guard sleep.deepSleepMinutes != nil || sleep.remSleepMinutes != nil else { return yPosition }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 80, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Sleep Architecture", bundle: bundle), yPosition: y, pageRect: pageRect)
        y = drawWrappedText(
            String(localized: "Sleep architecture describes how your sleep is distributed across stages throughout the night. A typical night follows a predictable pattern: deep sleep (slow-wave) is concentrated in the first half of the night, while REM sleep increases in the second half.", bundle: bundle),
            style: .explanation, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect
        )
        for metric in sleepArchitectureRows(sleep: sleep, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    private func sleepArchitectureRows(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> [DeepDiveMetric] {
        [
            deepSleepRow(sleep: sleep, bundle: bundle),
            remSleepRow(sleep: sleep, bundle: bundle),
            lightSleepRow(sleep: sleep, bundle: bundle)
        ].compactMap { $0 }
    }

    private func deepSleepRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveMetric? {
        guard let deep = sleep.deepSleepMinutes else { return nil }
        let deepPct = sleep.totalSleepMinutes > 0 ? Double(deep) / Double(sleep.totalSleepMinutes) * 100 : 0
        let deepFormatted = reportHoursMinutes(deep)
        return DeepDiveMetric(
            name: String(localized: "Deep Sleep (N3/SWS)", bundle: bundle), value: "\(deepFormatted) (\(reportNumber(deepPct, fractionDigits: 0, keeping: { interpretDeepSleep(deepPct: $0, deepMinutes: deep) }))%)",
            explanation: String(localized: "Slow-wave sleep (Stage N3) — the most physically restorative stage. Growth hormone secretion peaks during deep sleep, driving muscle repair, immune function, and tissue regeneration. Adults typically need 60–120 minutes (15–25% of total sleep). Deep sleep is front-loaded — most occurs in the first 3 hours. Alcohol, aging, and heavy sustained training load reduce deep sleep percentage.", bundle: bundle),
            interpretation: interpretDeepSleep(deepPct: deepPct, deepMinutes: deep)
        )
    }

    private func remSleepRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveMetric? {
        guard let rem = sleep.remSleepMinutes else { return nil }
        let remPct = sleep.totalSleepMinutes > 0 ? Double(rem) / Double(sleep.totalSleepMinutes) * 100 : 0
        let remFormatted = reportHoursMinutes(rem)
        return DeepDiveMetric(
            name: String(localized: "REM Sleep", bundle: bundle), value: "\(remFormatted) (\(reportNumber(remPct, fractionDigits: 0, keeping: { interpretREMSleep(remPct: $0, remMinutes: rem) }))%)",
            explanation: String(localized: "Rapid Eye Movement sleep — critical for memory consolidation, emotional regulation, and motor learning. REM increases across the night, with the longest REM periods in the final 2 hours. Adults need 90–120 minutes (20–25% of total sleep). REM deprivation impairs skill acquisition and emotional resilience. Early wake times disproportionately cut REM.", bundle: bundle),
            interpretation: interpretREMSleep(remPct: remPct, remMinutes: rem)
        )
    }

    private func drawSleepTrendsSection(
        sleep _: PDFReportGenerator.SleepData,
        sleepTrend: PDFReportGenerator.SleepTrendData?,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        guard let trend = sleepTrend, trend.nightsAnalyzed > 2 else { return yPosition }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 60, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Sleep Trends (\(trend.nightsAnalyzed) nights)", bundle: bundle), yPosition: y, pageRect: pageRect)
        y = drawWrappedText(sleepTrendSummary(trend, bundle: bundle), style: .body, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        guard let avgDeep = trend.averageDeepSleepMinutes, avgDeep > 0 else { return y }
        return drawWrappedText(
            String(localized: "Average deep sleep: \(String(format: "%.0f", locale: LanguageManager.appLocale, avgDeep)) minutes per night.", bundle: bundle),
            style: .body, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect
        )
    }
}

private func sleepDurationRows(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> [DeepDiveReportRenderer.DeepDiveMetric] {
    [
        totalSleepTimeRow(sleep: sleep, bundle: bundle),
        sleepEfficiencyRow(sleep: sleep, bundle: bundle),
        timeInBedRow(sleep: sleep, bundle: bundle),
        timeAwakeRow(sleep: sleep, bundle: bundle)
    ].compactMap { $0 }
}

private func totalSleepTimeRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    let totalHours = Double(sleep.totalSleepMinutes) / 60.0
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Total Sleep Time", bundle: bundle), value: sleep.totalSleepFormatted,
        explanation: String(localized: "Time actually spent asleep (excludes awake periods during the night). The National Sleep Foundation recommends 7–9 hours for adults 18–64, and 7–8 hours for adults 65+. Below 6 hours consistently is associated with impaired cognitive function, weakened immune response, and reduced training adaptation in athletes (Watson et al. 2015).", bundle: bundle),
        interpretation: totalHours >= 7.0 ? String(localized: "Within recommended range — supports optimal recovery", bundle: bundle) :
            (
                totalHours >= 6.0 ? String(localized: "Slightly below recommended — aim for 7+ hours", bundle: bundle) :
                    String(localized: "Below 6 hours — sleep debt is accumulating, recovery will be impaired", bundle: bundle)
            )
    )
}

/// Shows "Not measured" with no interpretation when the night's wake was not measured.
private func sleepEfficiencyRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    let explanation = String(localized: "Percentage of time in bed actually spent asleep. Efficiency above 85% is considered good; above 90% is excellent. Low efficiency (<80%) usually means broken sleep or time in bed awake.", bundle: bundle)
    guard let effPct = sleep.sleepEfficiency else {
        return DeepDiveReportRenderer.DeepDiveMetric(
            name: String(localized: "Sleep Efficiency", bundle: bundle), value: String(localized: "Not measured", bundle: bundle),
            explanation: explanation, interpretation: nil
        )
    }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Sleep Efficiency", bundle: bundle), value: "\(reportNumber(effPct, fractionDigits: 0, keeping: { sleepEfficiencyReading($0, bundle: bundle) }))%",
        explanation: explanation,
        interpretation: sleepEfficiencyReading(effPct, bundle: bundle)
    )
}

func sleepEfficiencyReading(_ effPct: Double, bundle: Bundle) -> String {
    if effPct >= 90 { return String(localized: "Excellent efficiency — sleep is well-consolidated", bundle: bundle) }
    if effPct >= 85 { return String(localized: "Good — sleep is mostly consolidated", bundle: bundle) }
    if effPct >= 80 { return String(localized: "Fair — some fragmentation present", bundle: bundle) }
    return String(localized: "Below 80% — significant sleep disruption", bundle: bundle)
}

private func timeInBedRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    let inBedFormatted = reportHoursMinutes(sleep.inBedMinutes)
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Time In Bed", bundle: bundle), value: inBedFormatted,
        explanation: String(localized: "Total time from lights-out to final wake. The difference between in-bed time and sleep time is your wake-after-sleep-onset (WASO) plus sleep onset latency. Spending >30 minutes awake in bed may reinforce insomnia patterns — cognitive behavioral therapy for insomnia (CBT-I) uses stimulus control to address this.", bundle: bundle),
        interpretation: nil
    )
}

/// Nil when the night had no recorded wake time — the row is omitted rather
/// than printed as "0m", which reads like a measurement instead of an absence.
private func timeAwakeRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard sleep.awakeMinutes > 0 else { return nil }
    let awakeFormatted = reportHoursMinutes(sleep.awakeMinutes)
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Time Awake", bundle: bundle), value: awakeFormatted,
        explanation: String(localized: "Total wake time during the sleep period. Brief awakenings (<5 minutes each, totaling <30 minutes) are normal and often not remembered. Excessive wake time fragments sleep architecture and reduces the restorative benefits of deep sleep and REM cycles.", bundle: bundle),
        interpretation: sleep.awakeMinutes < 30 ? String(localized: "Minimal wake time — sleep well-consolidated", bundle: bundle) :
            (
                sleep.awakeMinutes < 60 ? String(localized: "Some disruption — still within acceptable range", bundle: bundle) :
                    String(localized: "Significant wake time — may impair recovery quality", bundle: bundle)
            )
    )
}

/// Light sleep (core). `totalSleepMinutes` already EXCLUDES awake time
/// (it is deep+rem+core), so subtracting awake again would double-count it and
/// make deep/rem/light sum to less than 100 (matches PDFReportGenerator+SleepAnalysisSection.swift). Both
/// deep and REM must be measured: a missing stage counted as 0 would be
/// reported as light sleep.
private func lightSleepRow(sleep: PDFReportGenerator.SleepData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let deep = sleep.deepSleepMinutes, let rem = sleep.remSleepMinutes else { return nil }
    let light = sleep.totalSleepMinutes - deep - rem
    guard light > 0 else { return nil }
    let lightPct = sleep.totalSleepMinutes > 0 ? Double(light) / Double(sleep.totalSleepMinutes) * 100 : 0
    let lightFormatted = reportHoursMinutes(light)
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Light Sleep (N1/N2)", bundle: bundle), value: "\(lightFormatted) (\(reportNumber(lightPct, fractionDigits: 0, keeping: { interpretLightSleep(percent: $0, bundle: bundle) }))%)",
        explanation: String(localized: "Stages N1 (light drowsiness) and N2 (true light sleep with sleep spindles and K-complexes). N2 sleep spindles are essential for memory consolidation and motor learning. Light sleep typically comprises 50–60% of total sleep and serves as the transition between wake, deep, and REM stages. It's not 'wasted' sleep — sleep spindles in N2 actively process and consolidate information.", bundle: bundle),
        interpretation: interpretLightSleep(percent: lightPct, bundle: bundle)
    )
}

/// Bands on the 50–60% share the row's explanation calls typical.
func interpretLightSleep(percent: Double, bundle: Bundle) -> String {
    if percent < 50 { return String(localized: "Below 50% — less light sleep than typical", bundle: bundle) }
    if percent <= 60 { return String(localized: "50–60% — the typical share of light sleep", bundle: bundle) }
    return String(localized: "Above 60% — more light sleep than typical", bundle: bundle)
}

private func sleepTrendSummary(_ trend: PDFReportGenerator.SleepTrendData, bundle: Bundle) -> String {
    let averageMinutes = trend.averageSleepMinutes.isFinite ? Int(trend.averageSleepMinutes.rounded()) : 0
    let avgFormatted = LocalizedDuration.hoursMinutes(minutes: averageMinutes)
    let effFormatted = trend.averageEfficiency.map { String(format: "%.0f%%", locale: LanguageManager.appLocale, $0) }
    var trendStr = if let effFormatted {
        String(localized: "Average: \(avgFormatted) at \(effFormatted) efficiency. ", bundle: bundle)
    } else {
        String(localized: "Average: \(avgFormatted).", bundle: bundle) + " "
    }
    switch trend.trend {
    case .improving: trendStr += String(localized: "Trend: Improving — sleep quality is getting better.", bundle: bundle)
    case .declining: trendStr += String(localized: "Trend: Declining — sleep quality has dropped recently.", bundle: bundle)
    case .stable: trendStr += String(localized: "Trend: Stable — consistent sleep patterns.", bundle: bundle)
    case .insufficient: trendStr += String(localized: "Insufficient data for reliable trend detection.", bundle: bundle)
    }
    return trendStr
}
