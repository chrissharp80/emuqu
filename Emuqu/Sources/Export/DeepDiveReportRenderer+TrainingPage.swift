// The training deep-dive page: CTL/ATL/TSB, ACWR, yesterday's load and VO2max.

import Foundation
import PDFKit
import UIKit

extension DeepDiveReportRenderer {
    /// `moment` says which point in time the numbers are from
    /// (`reportLoadMoment`).
    func drawDeepTrainingAnalysis(
        training: TrainingContext,
        moment: String,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let bundle = LanguageManager.appBundle
        var y = yPosition
        y = drawDeepDiveSectionTitle(String(localized: "Training Load — Complete Analysis", bundle: bundle), yPosition: y, pageRect: pageRect)
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        y = drawWrappedText(moment, style: .explanation, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect)

        y = drawPMCMetricsSection(training: training, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawACWRSection(training: training, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawYesterdayTrainingSection(training: training, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawVO2MaxSection(training: training, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        return y
    }

    private func drawPMCMetricsSection(
        training: TrainingContext,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = drawSubsectionHeading(String(localized: "Fitness, fatigue, form", bundle: bundle), yPosition: yPosition, pageRect: pageRect)
        y = drawWrappedText(
            String(localized: "This model tracks the relationship between fitness (chronic training load) and fatigue (acute training load). Your body adapts to consistent training stress (fitness rises) but needs recovery from recent efforts (fatigue). Form (TSB) = Fitness - Fatigue. It is bookkeeping on your training history, not a measurement of your physiology: a positive Form usually accompanies feeling fresh, rather than predicting how you will perform.", bundle: bundle),
            style: .explanation, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect

        )
        for metric in pmcRows(training: training, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    private func pmcRows(training: TrainingContext, bundle: Bundle) -> [DeepDiveMetric] {
        [ctlRow(training: training, bundle: bundle),
         atlRow(training: training, bundle: bundle),
         tsbRow(training: training, bundle: bundle)]
    }

    private func ctlRow(training: TrainingContext, bundle: Bundle) -> DeepDiveMetric {
        DeepDiveMetric(
            name: String(localized: "CTL (Chronic Training Load / Fitness)", bundle: bundle), value: reportNumber(training.ctl, fractionDigits: 0, keeping: { interpretCTL($0) }),
            explanation: String(localized: "42-day exponentially weighted moving average (EWMA) of daily training load. Represents your accumulated fitness — the training your body has adapted to. Higher CTL means higher work capacity. CTL rises slowly with consistent training and decays slowly during rest. A 1-point CTL increase requires approximately 1 load point above your daily average, sustained daily.", bundle: bundle),
            interpretation: interpretCTL(training.ctl)
        )
    }

    private func atlRow(training: TrainingContext, bundle: Bundle) -> DeepDiveMetric {
        DeepDiveMetric(
            name: String(localized: "ATL (Acute Training Load / Fatigue)", bundle: bundle), value: reportNumber(training.atl, fractionDigits: 0, keeping: { interpretATL($0, ctl: training.ctl) }),
            explanation: String(localized: "7-day EWMA of daily training load. Represents recent training fatigue — the stress your body hasn't yet adapted to. ATL responds quickly to training changes: it spikes after hard efforts and drops during rest days. When ATL significantly exceeds CTL, recent load is outpacing your fitness base — a descriptive signal that an easier session or recovery day is worth considering. Emuqu does not interpret this ratio as a clinical risk score.", bundle: bundle),
            interpretation: interpretATL(training.atl, ctl: training.ctl)
        )
    }

    private func tsbRow(training: TrainingContext, bundle: Bundle) -> DeepDiveMetric {
        DeepDiveMetric(
            name: String(localized: "TSB (Training-Load Balance / Form)", bundle: bundle), value: reportSignedNumber(training.tsb, fractionDigits: 0, keeping: { interpretTSB($0) }),
            explanation: String(localized: "CTL minus ATL. Positive TSB means fitness exceeds fatigue — you're relatively fresh and ready to perform. Negative TSB means recent training is creating more fatigue than your base can easily absorb. For peak performance, aim for TSB between +5 and +25. For productive training, TSB between -10 and -30 is the adaptive zone. Below -30, you're carrying significant accumulated fatigue — recovery sessions become more important.", bundle: bundle),
            interpretation: interpretTSB(training.tsb)
        )
    }

    private func drawACWRSection(
        training: TrainingContext,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = yPosition
        // ── ACWR ──
        if let acr = training.acuteChronicRatio {
            y = ensureSpace(needed: 60, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = drawSubsectionHeading(String(localized: "Acute:Chronic Workload Ratio (ACWR)", bundle: bundle), yPosition: y, pageRect: pageRect)

            y = drawMetricWithExplanation(
                DeepDiveMetric(
                    name: "ACWR", value: reportNumber(acr, fractionDigits: 2, keeping: { interpretACWR($0) }),
                    explanation: String(localized: "ATL divided by CTL — a ratio of recent load to your longer-term fitness base. Originally framed by Gabbett (2016) as having a 0.8–1.3 \"sweet spot,\" but Impellizzeri et al. (2020/2021) demonstrated that the chronic denominator carries little real signal — random numbers in the chronic position produce nearly identical odds ratios for injury. Emuqu shows ACWR for context but does not use it in the Recovery Score and does not present it as an injury predictor. Treat it as one descriptive number among several: ratio above ~1.3 means recent load is above your usual range; above ~1.5 means a sharper increase that's worth easing back from to absorb properly. Context matters more than the number itself.", bundle: bundle),
                    interpretation: interpretACWR(acr)
                ),
                y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }

        return y
    }

    private func drawYesterdayTrainingSection(
        training: TrainingContext,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        guard training.yesterdayLoad > 0 else { return yPosition }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 40, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Recent Training Context", bundle: bundle), yPosition: y, pageRect: pageRect)
        let metric = yesterdayLoadRow(training: training, bundle: bundle)
        return drawMetricWithExplanation(
            metric, y: y, contentWidth: contentWidth,
            pageNumber: &pageNumber, context: context, pageRect: pageRect
        )
    }

    private func drawVO2MaxSection(
        training: TrainingContext,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = yPosition
        // ── VO2max ──
        if let vo2 = training.vo2Max {
            y = drawMetricWithExplanation(
                DeepDiveMetric(
                    name: String(localized: "Estimated VO₂max", bundle: bundle), value: "\(reportNumber(vo2, fractionDigits: 1, keeping: { interpretVO2Max($0) })) mL/kg/min",
                    explanation: String(localized: "Maximum oxygen consumption — a standard measure of aerobic capacity. Higher values indicate greater aerobic capacity. Context: VO₂max declines ~1% per year after age 30 without training. Top endurance athletes exceed 70 mL/kg/min.", bundle: bundle),
                    interpretation: interpretVO2Max(vo2)
                ),
                y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }

        return y
    }
}

/// The day before's load on the TSS scale every other load figure is on
/// (`TrainingContext.yesterdayLoad`), graded by the daily-load bands
/// (`TrainingLoadBands`).
func yesterdayLoadRow(training: TrainingContext, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    let load = training.yesterdayLoad
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Yesterday's load", bundle: bundle), value: reportNumber(load, fractionDigits: 0, keeping: { yesterdayLoadReading($0, bundle: bundle) }),
        explanation: String(localized: "Training load from your most recent day of training, on the TSS scale that ATL and CTL use (100 = one hour at your threshold). Values <50 are light; 50–150 moderate; 150–300 hard; >300 very hard. Recovery from yesterday's session directly influences today's HRV and readiness.", bundle: bundle),
        interpretation: yesterdayLoadReading(load, bundle: bundle)
    )
}

/// A day's load against the daily-load bands (`TrainingLoadBands`).
func yesterdayLoadReading(_ load: Double, bundle: Bundle) -> String {
    if load < TrainingLoadBands.moderateFrom { return String(localized: "Light day — minimal recovery demand", bundle: bundle) }
    if load < TrainingLoadBands.hardFrom { return String(localized: "Moderate load — normal recovery expected within 24h", bundle: bundle) }
    if load < TrainingLoadBands.veryHardFrom { return String(localized: "Heavy load — may take 24–48h for full HRV recovery", bundle: bundle) }
    return String(localized: "Very heavy load — expect 36–72h for complete parasympathetic rebound", bundle: bundle)
}
