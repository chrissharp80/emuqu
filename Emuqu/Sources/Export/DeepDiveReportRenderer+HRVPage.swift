// The HRV deep-dive page: time domain, frequency domain, nonlinear, ANS and the
// 7-session context, with the row (name, value, explanation, banded reading) each metric prints.

import Foundation
import PDFKit
import UIKit

extension DeepDiveReportRenderer {
    /// The HRV deep-dive page.
    ///
    /// Five independent sections, each threading the same `y` cursor down the
    /// page, so they are five functions rather than one 300-line body.
    func drawDeepHRVAnalysis(
        result: HRVAnalysisResult,
        session: HRVSession,
        recentSessions: [HRVSession],
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        var y = drawDeepDiveSectionTitle(
            String(localized: "Heart Rate Variability — Complete Analysis", bundle: LanguageManager.appBundle),
            yPosition: yPosition,
            pageRect: pageRect
        )
        y = drawTimeDomainMetrics(result: result, session: session, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawFrequencyDomainMetrics(result: result, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawNonlinearMetrics(result: result, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        y = drawANSMetrics(result: result, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        return drawBaselineContext(
            result: result, session: session, recentSessions: recentSessions,
            pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect
        )
    }

    private func drawTimeDomainMetrics(
        result: HRVAnalysisResult,
        session: HRVSession,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 80, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Time Domain Metrics", bundle: bundle), yPosition: y, pageRect: pageRect)
        for metric in timeDomainRows(result: result, session: session, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    private func drawFrequencyDomainMetrics(
        result: HRVAnalysisResult,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        guard let fd = result.frequencyDomain else { return yPosition }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 80, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Frequency Domain Metrics", bundle: bundle), yPosition: y, pageRect: pageRect)
        y = drawWrappedText(
            String(localized: "Frequency domain analysis decomposes your heart rhythm into spectral bands using Fourier transform. Each band reflects different physiological control mechanisms operating at different time scales.", bundle: bundle),
            style: .explanation, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect
        )
        for metric in frequencyDomainRows(fd: fd, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    private func drawNonlinearMetrics(
        result: HRVAnalysisResult,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 80, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Nonlinear Dynamics", bundle: bundle), yPosition: y, pageRect: pageRect)
        y = drawWrappedText(
            String(localized: "Nonlinear analysis describes the complexity and fractal structure of heart-rate regulation — patterns that linear metrics (RMSSD, SDNN) cannot capture. These metrics describe how regular or complex last night's beat pattern was. They add context; they are not a verdict.", bundle: bundle),
            style: .explanation, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect
        )
        for metric in nonlinearRows(result: result, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    /// The Poincaré rows are marked, and not read, when they are estimates.
    private func nonlinearRows(result: HRVAnalysisResult, bundle: Bundle) -> [DeepDiveMetric] {
        let nl = result.nonlinear
        return [
            estimable(sd1Row(nl: nl, bundle: bundle), as: .sd1, in: result),
            estimable(sd2Row(nl: nl, bundle: bundle), as: .sd2, in: result),
            estimable(sd1Sd2RatioRow(nl: nl, bundle: bundle), as: .sd1Sd2Ratio, in: result),
            dfaAlpha1Row(nl: nl, bundle: bundle),
            dfaAlpha2Row(nl: nl, bundle: bundle),
            sampleEntropyRow(nl: nl, bundle: bundle),
            approxEntropyRow(nl: nl, bundle: bundle)
        ].compactMap { $0 }
    }

    private func sampleEntropyRow(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveMetric? {
        guard let se = nl.sampleEntropy else { return nil }
        return DeepDiveMetric(
            name: String(localized: "Sample Entropy", bundle: bundle), value: reportNumber(se, fractionDigits: 3, keeping: { sampleEntropyReading($0, bundle: bundle) }),
            explanation: String(localized: "Measures unpredictability/complexity of the RR series. Higher entropy = more complex, irregular patterns. Lower entropy = more regular, template-like patterns, which often follow heavy training load, stress or short sleep. Unlike approximate entropy, sample entropy avoids self-matching bias. Typical range during sleep: 0.8–2.0.", bundle: bundle),
            interpretation: sampleEntropyReading(se, bundle: bundle)
        )
    }

    private func drawANSMetrics(
        result: HRVAnalysisResult,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        guard let ans = result.ansMetrics else { return yPosition }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 80, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Autonomic Nervous System Indexes", bundle: bundle), yPosition: y, pageRect: pageRect)
        for metric in ansRows(ans: ans, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        return y
    }

    private func drawBaselineContext(
        result: HRVAnalysisResult,
        session: HRVSession,
        recentSessions: [HRVSession],
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        // The direction is the summary's own verdict (`TrendVerdict.nightVerdict`
        // over the same sessions), so the two sections cannot disagree. The
        // millisecond comparison reads the 7 trend nights just before this one.
        let earlier = recentSessions
            .filter { TrendVerdict.isTrendNight($0) && $0.id != session.id && $0.startDate < session.startDate }
            .sorted { $0.startDate > $1.startDate }
        let recent = earlier.prefix(7).compactMap(\.rmssd)
        guard recent.count >= 3 else { return yPosition + 10 }
        let verdict = TrendVerdict.nightVerdict(rmssd: result.timeDomain.rmssd, of: session, among: recentSessions)
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 60, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = drawSubsectionHeading(String(localized: "Last-7-Session Trend", bundle: bundle), yPosition: y, pageRect: pageRect)
        let text = lastSevenTrendText(rmssd: result.timeDomain.rmssd, recent: recent, movement: verdict.movement, bundle: bundle)
        y = drawWrappedText(text, style: .body, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return y + 10
    }
}

// MARK: - Banded interpretation
//
// `banded` states the bands in order, top to bottom, which is the order
// they are reasoned about, rather than as nested ternaries the reader has
// to unwind right-to-left.

private func banded(_ value: Double, _ cases: [(Double, String)], else fallback: String) -> String {
    for (threshold, text) in cases where value > threshold {
        return text
    }
    return fallback
}

private func bandedAscending(_ value: Double, _ cases: [(Double, String)], else fallback: String) -> String {
    for (threshold, text) in cases where value < threshold {
        return text
    }
    return fallback
}

func sampleEntropyReading(_ se: Double, bundle: Bundle) -> String {
    banded(se, [
        (1.0, String(localized: "Higher complexity", bundle: bundle)),
        (0.5, String(localized: "Moderate complexity", bundle: bundle))
    ], else: String(localized: "Lower — more regular than usual; compare with your own trend", bundle: bundle))
}

func triangularIndexReading(_ tri: Double, bundle: Bundle) -> String {
    banded(tri, [
        (20, String(localized: "Above 20", bundle: bundle)),
        (10, String(localized: "Moderate — some variability present", bundle: bundle))
    ], else: String(localized: "Below 10 — lower than typical; compare with your own trend", bundle: bundle))
}

func vlfReading(_ vlf: Double, bundle: Bundle) -> String {
    banded(vlf, [
        (500, String(localized: "Above 500 ms²", bundle: bundle)),
        (100, String(localized: "Moderate VLF", bundle: bundle))
    ], else: String(localized: "Low VLF — read it against your own recent nights", bundle: bundle))
}

func hfReading(_ hf: Double, bundle: Bundle) -> String {
    banded(hf, [
        (300, String(localized: "Strong HF power — robust parasympathetic activity", bundle: bundle)),
        (100, String(localized: "Moderate parasympathetic activity", bundle: bundle))
    ], else: String(localized: "Low HF — reduced vagal modulation", bundle: bundle))
}

/// A position in the 0.5–2.0 resting range the Metric Guide quotes, not a
/// nervous-system state: LF is not a sympathetic signal (Billman 2013).
func lfHfReading(_ ratio: Double, bundle: Bundle) -> String {
    if ratio < 0.5 { return String(localized: "Below 0.5 — HF power well above LF", bundle: bundle) }
    if ratio <= 2.0 { return String(localized: "0.5–2.0 — the usual resting range", bundle: bundle) }
    return String(localized: "Above 2.0 — LF power well above HF; slow breathing raises it", bundle: bundle)
}

func totalPowerReading(_ totalPower: Double, bundle: Bundle) -> String {
    banded(totalPower, [
        (2000, String(localized: "Strong total power — robust autonomic regulation", bundle: bundle)),
        (500, String(localized: "Moderate overall variability", bundle: bundle))
    ], else: String(localized: "Low total power — reduced autonomic modulation", bundle: bundle))
}

/// HF n.u. against the share typical during sleep the row's explanation
/// quotes. One short window does not settle autonomic balance, and breathing
/// rate moves it as much as vagal activity, so it names no nervous-system
/// state.
func normalizedUnitsReading(hfNu: Double, bundle: Bundle) -> String {
    hfNu > 50
        ? String(localized: "HF above 50% — the share typical during sleep", bundle: bundle)
        : String(localized: "HF at or below 50% — less than typical during sleep; breathing rate moves it as much as vagal activity", bundle: bundle)
}

func stressIndexReading(_ si: Double, bundle: Bundle) -> String {
    bandedAscending(si, [
        (HRVThresholds.stressIndexLow, String(localized: "Low stress — parasympathetic-dominant state", bundle: bundle)),
        (HRVThresholds.stressIndexNormal, String(localized: "Normal range", bundle: bundle)),
        (HRVThresholds.stressIndexElevated, String(localized: "Elevated — sympathetic activation present", bundle: bundle))
    ], else: String(localized: "High stress index — significant sympathetic drive", bundle: bundle))
}

func pnsIndexReading(_ pns: Double, bundle: Bundle) -> String {
    banded(pns, [
        (1.0, String(localized: "Excellent — well above average parasympathetic activity", bundle: bundle)),
        (0, String(localized: "Above average", bundle: bundle)),
        (-1.0, String(localized: "Below average — vagal tone could be stronger", bundle: bundle))
    ], else: String(localized: "Low — parasympathetic activity significantly reduced", bundle: bundle))
}

func snsIndexReading(_ sns: Double, bundle: Bundle) -> String {
    bandedAscending(sns, [
        (-1.0, String(localized: "Very low sympathetic — deep recovery state", bundle: bundle)),
        (0, String(localized: "Low sympathetic — expected during rest", bundle: bundle)),
        (1.0, String(localized: "Moderately elevated — some sympathetic tone", bundle: bundle))
    ], else: String(localized: "Elevated — sympathetic activation present during rest", bundle: bundle))
}

func readinessReading(_ readiness: Double, bundle: Bundle) -> String {
    if readiness >= 7.0 {
        return String(
            localized: "High readiness — strong underlying capacity. This reads capacity, not today's recovery; check your Recovery score before going hard.",
            bundle: bundle
        )
    }
    if readiness >= 4.5 { return String(localized: "Moderate readiness — listen to your body", bundle: bundle) }
    return String(localized: "Low readiness — prioritize recovery today", bundle: bundle)
}

/// SDNN, pNN50, SDSD and mean RR / mean HR are marked, and not read, when
/// they are estimates.
private func timeDomainRows(result: HRVAnalysisResult, session: HRVSession, bundle: Bundle) -> [DeepDiveReportRenderer.DeepDiveMetric] {
    let td = result.timeDomain
    return [
        rmssdRow(result: result, session: session, bundle: bundle),
        estimable(sdnnRow(td: td, session: session, bundle: bundle), as: .sdnn, in: result),
        estimable(meanRRRow(td: td, session: session, bundle: bundle), as: .meanRR, in: result),
        estimable(pnn50Row(td: td, session: session, bundle: bundle), as: .pnn50, in: result),
        estimable(sdsdRow(td: td, session: session, bundle: bundle), as: .sdsd, in: result),
        triangularIndexRow(td: td, session: session, bundle: bundle)
    ].compactMap { $0 }
}

/// `metric` with its value marked as an estimate, and no reading, when
/// `result` holds it as one: an estimate is not read against bands.
private func estimable(
    _ metric: DeepDiveReportRenderer.DeepDiveMetric, as estimated: EstimatedMetric, in result: HRVAnalysisResult
) -> DeepDiveReportRenderer.DeepDiveMetric {
    guard result.isEstimated(estimated) else { return metric }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: metric.name, value: result.markingEstimate(metric.value, for: estimated),
        explanation: metric.explanation, interpretation: nil
    )
}

private func rmssdRow(result: HRVAnalysisResult, session: HRVSession, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    let td = result.timeDomain
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: "RMSSD", value: "\(reportNumber(td.rmssd, fractionDigits: 1, keeping: { interpretRMSSD($0, session: session) })) ms",
        explanation: rmssdExplanation(result: result, session: session, bundle: bundle),
        interpretation: interpretRMSSD(td.rmssd, session: session)
    )
}

/// Names the window the reading came from at its own length: a window is at
/// least 5 minutes and 400 beats, so it is rarely exactly 5 minutes. A
/// HealthKit summary import has no raw RR and no window.
private func rmssdExplanation(result: HRVAnalysisResult, session: HRVSession, bundle: Bundle) -> String {
    guard !(session.rrSeries?.points.isEmpty ?? true) else {
        return String(localized: "Root mean square of successive RR differences — the most widely used time-domain measure of beat-to-beat (vagal) variation. Read it against your own baseline rather than other people's. This reading was imported as a summary value; the underlying beat-to-beat intervals aren't available for windowed re-analysis.", bundle: bundle)
    }
    guard let seconds = analysisWindowSeconds(result) else {
        return String(localized: "Root mean square of successive RR differences — the most widely used time-domain measure of beat-to-beat (vagal) variation. Read it against your own baseline rather than other people's. Your reading reflects the analysis window selected for optimal data quality.", bundle: bundle)
    }
    let length = PDFDurationText.minutesSeconds(seconds)
    return String(localized: "Root mean square of successive RR differences — the most widely used time-domain measure of beat-to-beat (vagal) variation. Read it against your own baseline rather than other people's. Your reading reflects the \(length) analysis window selected for optimal data quality.", bundle: bundle)
}

/// The analysis window's length in whole seconds, first beat to last; nil
/// when the result does not hold both ends or they are out of order.
func analysisWindowSeconds(_ result: HRVAnalysisResult) -> Int? {
    guard let start = result.windowStartMs, let end = result.windowEndMs, end > start else { return nil }
    return Int(clamping: (end - start) / 1_000)
}

private func sdnnRow(td: TimeDomainMetrics, session: HRVSession, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: "SDNN", value: "\(reportNumber(td.sdnn, fractionDigits: 1, keeping: interpretSDNN)) ms",
        explanation: String(localized: "Standard deviation of all normal-to-normal intervals — total HRV power reflecting both sympathetic and parasympathetic contributions. In short recordings (<5 min), SDNN primarily reflects parasympathetic modulation. In 24-hour recordings, it also captures circadian and thermoregulatory rhythms.", bundle: bundle),
        interpretation: interpretSDNN(td.sdnn)
    )
}

private func meanRRRow(td: TimeDomainMetrics, session: HRVSession, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Mean RR / Mean HR", bundle: bundle), value: "\(String(format: "%.1f", locale: LanguageManager.appLocale, td.meanRR)) ms / \(reportNumber(td.meanHR, fractionDigits: 0, keeping: interpretMeanHR)) bpm",
        explanation: String(localized: "Average interval between heartbeats and corresponding heart rate during the analysis window. Lower resting HR generally indicates better cardiovascular fitness and parasympathetic dominance, though individual baselines vary significantly.", bundle: bundle),
        interpretation: interpretMeanHR(td.meanHR)
    )
}

private func pnn50Row(td: TimeDomainMetrics, session: HRVSession, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: "pNN50", value: "\(reportNumber(td.pnn50, fractionDigits: 1, keeping: interpretPNN50))%",
        explanation: String(localized: "Percentage of successive RR intervals differing by more than 50ms — a simple parasympathetic marker that correlates strongly with RMSSD. Values above 20% suggest strong vagal tone; below 5% suggest reduced beat-to-beat variability, often seen with heavy training load, poor sleep, or stress.", bundle: bundle),
        interpretation: interpretPNN50(td.pnn50)
    )
}

private func sdsdRow(td: TimeDomainMetrics, session: HRVSession, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: "SDSD", value: String(format: "%.1f ms", locale: LanguageManager.appLocale, td.sdsd),
        explanation: String(localized: "Standard deviation of successive differences — mathematically related to RMSSD (SDSD² ≈ RMSSD²). Included for completeness. It captures beat-to-beat variability driven by vagal modulation of the sinoatrial node.", bundle: bundle),
        interpretation: nil
    )
}

private func triangularIndexRow(td: TimeDomainMetrics, session: HRVSession, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let tri = td.triangularIndex else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "HRV Triangular Index", bundle: bundle), value: reportNumber(tri, fractionDigits: 1, keeping: { triangularIndexReading($0, bundle: bundle) }),
        explanation: String(localized: "Geometrical measure: total number of NN intervals divided by the height of the NN interval histogram. Less sensitive to ectopic beats than RMSSD/SDNN because it uses the distribution shape rather than individual intervals. Values above 20 are common in adults at rest.", bundle: bundle),
        interpretation: triangularIndexReading(tri, bundle: bundle)
    )
}

private func frequencyDomainRows(fd: FrequencyDomainMetrics, bundle: Bundle) -> [DeepDiveReportRenderer.DeepDiveMetric] {
    [
        vlfRow(fd: fd, bundle: bundle),
        lfRow(fd: fd, bundle: bundle),
        hfRow(fd: fd, bundle: bundle),
        lfHfRatioRow(fd: fd, bundle: bundle),
        totalPowerRow(fd: fd, bundle: bundle),
        normalizedUnitsRow(fd: fd, bundle: bundle)
    ].compactMap { $0 }
}

private func vlfRow(fd: FrequencyDomainMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let vlf = fd.vlf else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "VLF (Very Low Frequency)", bundle: bundle), value: "\(reportNumber(vlf, fractionDigits: 0, keeping: { vlfReading($0, bundle: bundle) })) ms²",
        explanation: String(localized: "0.003–0.04 Hz band. Reflects thermoregulatory, hormonal, and renin-angiotensin system activity. In overnight recordings, it captures slow oscillations in autonomic outflow.", bundle: bundle),
        interpretation: vlfReading(vlf, bundle: bundle)
    )
}

private func lfRow(fd: FrequencyDomainMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "LF (Low Frequency)", bundle: bundle), value: String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.lf),
        explanation: String(localized: "0.04–0.15 Hz band. Reflects a mix of sympathetic and parasympathetic activity, modulated by the baroreflex. Often misinterpreted as 'sympathetic only' — it actually requires intact vagal pathways. Low LF can indicate either relaxation OR sympathetic withdrawal.", bundle: bundle),
        interpretation: nil
    )
}

private func hfRow(fd: FrequencyDomainMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "HF (High Frequency)", bundle: bundle), value: "\(reportNumber(fd.hf, fractionDigits: 0, keeping: { hfReading($0, bundle: bundle) })) ms²",
        explanation: String(localized: "0.15–0.40 Hz band. Driven almost entirely by parasympathetic (vagal) activity at the respiratory frequency. This is the frequency-domain equivalent of RMSSD. Tracks respiratory sinus arrhythmia — the natural HR acceleration during inhalation and deceleration during exhalation.", bundle: bundle),
        interpretation: hfReading(fd.hf, bundle: bundle)
    )
}

private func lfHfRatioRow(fd: FrequencyDomainMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let ratio = fd.lfHfRatio else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "LF/HF Ratio", bundle: bundle), value: reportNumber(ratio, fractionDigits: 2, keeping: { lfHfReading($0, bundle: bundle) }),
        explanation: String(
            localized: "Long read as 'sympathovagal balance', an interpretation the evidence does not support (Billman 2013): LF is not a sympathetic signal. During sleep, ratios below 1.0 are common. Breathing rate moves it as much as anything else. Read it as a position in the range, alongside the absolute power values.",
            bundle: bundle
        ),
        interpretation: lfHfReading(ratio, bundle: bundle)
    )
}

private func totalPowerRow(fd: FrequencyDomainMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Total Power", bundle: bundle), value: "\(reportNumber(fd.totalPower, fractionDigits: 0, keeping: { totalPowerReading($0, bundle: bundle) })) ms²",
        // VLF needs a 10+ min window; on shorter windows it's
        // gated out and Total = LF + HF. Don't claim VLF is included.
        explanation: fd.vlf != nil
            ? String(localized: "Sum of VLF + LF + HF. Represents overall autonomic modulation of heart rate. Higher total power means more overall beat-to-beat variation. It declines with age and is reduced by chronic stress, heavy sustained training load, and illness.", bundle: bundle)
            : String(localized: "Sum of LF + HF. Represents overall autonomic modulation of heart rate. VLF requires a 10+ minute window to estimate reliably, so it is excluded from this shorter analysis. Higher total power means more overall beat-to-beat variation.", bundle: bundle),
        interpretation: totalPowerReading(fd.totalPower, bundle: bundle)
    )
}

private func normalizedUnitsRow(fd: FrequencyDomainMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let lfNu = fd.lfNu, let hfNu = fd.hfNu else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Normalized Units", bundle: bundle), value: "LF: \(String(format: "%.1f", locale: LanguageManager.appLocale, lfNu))% / HF: \(reportNumber(hfNu, fractionDigits: 1, keeping: { normalizedUnitsReading(hfNu: $0, bundle: bundle) }))%",
        explanation: String(localized: "LF and HF expressed as percentages of LF+HF (excluding VLF). Normalized units remove the influence of total power, making it easier to compare autonomic balance across individuals and time points. During sleep, HF n.u. typically exceeds 50%.", bundle: bundle),
        interpretation: normalizedUnitsReading(hfNu: hfNu, bundle: bundle)
    )
}

private func sd1Row(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: "SD1 (Poincaré)", value: String(format: "%.1f ms", locale: LanguageManager.appLocale, nl.sd1),
        explanation: String(localized: "Short-term beat-to-beat variability from the Poincaré plot. Mathematically equivalent to RMSSD/√2 — it's a geometric view of parasympathetic activity. The Poincaré plot graphs each RR interval against the previous one; SD1 is the width of the scatter perpendicular to the identity line.", bundle: bundle),
        interpretation: nil
    )
}

private func sd2Row(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: "SD2 (Poincaré)", value: String(format: "%.1f ms", locale: LanguageManager.appLocale, nl.sd2),
        explanation: String(localized: "Long-term variability along the identity line. Reflects both sympathetic and parasympathetic modulation, including baroreflex and breathing patterns. A larger SD2 relative to SD1 suggests strong slow oscillations (LF activity).", bundle: bundle),
        interpretation: nil
    )
}

private func sd1Sd2RatioRow(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric {
    DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "SD1/SD2 Ratio", bundle: bundle), value: reportNumber(nl.sd1Sd2Ratio, fractionDigits: 3, keeping: { interpretSD1SD2Ratio($0, bundle: bundle) }),
        explanation: String(localized: "The balance between short-term and long-term variability. Higher ratios mean more beat-to-beat variation relative to slow trends. During sleep, ratios of 0.3–0.6 are typical.", bundle: bundle),
        interpretation: interpretSD1SD2Ratio(nl.sd1Sd2Ratio, bundle: bundle)
    )
}

/// Bands on the 0.3–0.6 sleep range the row's explanation states.
func interpretSD1SD2Ratio(_ ratio: Double, bundle: Bundle) -> String {
    if ratio < 0.3 { return String(localized: "Below 0.3 — lower than typical during sleep", bundle: bundle) }
    if ratio <= 0.6 { return String(localized: "0.3–0.6 — typical during sleep", bundle: bundle) }
    return String(localized: "Above 0.6 — higher than typical during sleep", bundle: bundle)
}

private func dfaAlpha1Row(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let a1 = nl.dfaAlpha1 else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "DFA α1 (Detrended Fluctuation Analysis)", bundle: bundle), value: reportNumber(a1, fractionDigits: 3, keeping: interpretDFAAlpha1),
        explanation: String(localized: "Fractal scaling exponent for short-term correlations (4–16 beats). Measures how predictable the beat-to-beat pattern is. Values near 0.75–1.0 are the app's reference range at rest; readings above or below it are described relative to that range, not as a recovery state. Lower values are common in deep sleep.", bundle: bundle),
        interpretation: interpretDFAAlpha1(a1)
    )
}

private func dfaAlpha2Row(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let a2 = nl.dfaAlpha2 else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: "DFA α2", value: reportNumber(a2, fractionDigits: 3, keeping: { interpretDFAAlpha2($0, bundle: bundle) }),
        explanation: String(localized: "Long-term fractal scaling (16–64 beats). Captures slower regulatory patterns including thermoregulation and hormonal cycles. Less frequently used in recovery monitoring but provides context for overall autonomic complexity. Healthy range: 0.85–1.15.", bundle: bundle),
        interpretation: interpretDFAAlpha2(a2, bundle: bundle)
    )
}

/// Bands on the 0.85–1.15 healthy range the row's explanation states.
func interpretDFAAlpha2(_ a2: Double, bundle: Bundle) -> String {
    if a2 < 0.85 { return String(localized: "Below 0.85 — below the healthy range", bundle: bundle) }
    if a2 <= 1.15 { return String(localized: "0.85–1.15 — within the healthy range", bundle: bundle) }
    return String(localized: "Above 1.15 — above the healthy range", bundle: bundle)
}

private func approxEntropyRow(nl: NonlinearMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let ae = nl.approxEntropy else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Approximate Entropy", bundle: bundle), value: reportNumber(ae, fractionDigits: 3, keeping: { interpretApproxEntropy($0, bundle: bundle) }),
        explanation: String(localized: "Older entropy measure (Pincus 1991) — quantifies regularity in the RR time series. Similar interpretation to sample entropy but with known biases toward lower values in short datasets. Included for comparison with older literature. Healthy values typically >0.8.", bundle: bundle),
        interpretation: interpretApproxEntropy(ae, bundle: bundle)
    )
}

/// Reads the ">0.8" healthy value the row's explanation states.
func interpretApproxEntropy(_ ae: Double, bundle: Bundle) -> String {
    ae > 0.8
        ? String(localized: "Above 0.8 — within the typical healthy range", bundle: bundle)
        : String(localized: "0.8 or below — below the typical healthy range", bundle: bundle)
}

private func ansRows(ans: ANSMetrics, bundle: Bundle) -> [DeepDiveReportRenderer.DeepDiveMetric] {
    [
        stressIndexRow(ans: ans, bundle: bundle),
        pnsIndexRow(ans: ans, bundle: bundle),
        snsIndexRow(ans: ans, bundle: bundle),
        readinessRow(ans: ans, bundle: bundle),
        respirationRateRow(ans: ans, bundle: bundle)
    ].compactMap { $0 }
}

private func stressIndexRow(ans: ANSMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let si = ans.stressIndex else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Stress Index (Baevsky)", bundle: bundle), value: reportNumber(si, fractionDigits: 1, keeping: { stressIndexReading($0, bundle: bundle) }),
        explanation: String(
            localized: "Derived from the geometric properties of the RR interval histogram (Baevsky 1984). Reflects sympathetic activation and cardiovascular stress. Originally developed for space medicine. Values <100 suggest relaxation; 100–150 is the normal range; 150–200 is elevated; >200 is high, and >300 indicates significant sympathetic activation.",
            bundle: bundle
        ),
        interpretation: stressIndexReading(si, bundle: bundle)
    )
}

private func pnsIndexRow(ans: ANSMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let pns = ans.pnsIndex else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "PNS Index", bundle: bundle), value: reportSignedNumber(pns, fractionDigits: 2, keeping: { pnsIndexReading($0, bundle: bundle) }),
        explanation: String(localized: "Emuqu's own Parasympathetic Nervous System index — composite of Mean RR, RMSSD, and SD1 compared to published population norms. Zero is the population average. Positive values indicate above-average parasympathetic activity; negative values indicate below-average. Values >+1.0 suggest excellent vagal tone.", bundle: bundle),
        interpretation: pnsIndexReading(pns, bundle: bundle)
    )
}

private func snsIndexRow(ans: ANSMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let sns = ans.snsIndex else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "SNS Index", bundle: bundle), value: reportSignedNumber(sns, fractionDigits: 2, keeping: { snsIndexReading($0, bundle: bundle) }),
        explanation: String(localized: "Emuqu's own Sympathetic Nervous System index — composite of Mean HR, Stress Index, and SD2 compared to resting reference values. Zero is the reference average. During sleep, values should be negative (low sympathetic). Positive values during rest suggest incomplete sympathetic withdrawal — possibly from caffeine, alcohol, or training stress.", bundle: bundle),
        interpretation: snsIndexReading(sns, bundle: bundle)
    )
}

private func readinessRow(ans: ANSMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let readiness = ans.readinessScore else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "HRV Readiness", bundle: bundle),
        value: "\(reportNumber(readiness, fractionDigits: 1, keeping: { readinessReading($0, bundle: bundle) })) / 10",
        explanation: String(
            localized: "Composite readiness score built from tonight's RMSSD against your baseline from up to your last 60 nights (not the last-7-session average on this page), DFA α1 and the gap between the PNS and SNS indexes. Recent hard training raises it, so a dip in HRV that the training explains is not counted against you. Above 7.0 is high capacity; 4.5–7.0 is moderate; below 4.5 suggests prioritizing recovery. It reads capacity, not today's recovery.",
            bundle: bundle
        ),
        interpretation: readinessReading(readiness, bundle: bundle)
    )
}

private func respirationRateRow(ans: ANSMetrics, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let resp = ans.respirationRate else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "HRV-Derived Respiration Rate", bundle: bundle), value: reportBreathsPerMinute(resp, keeping: { respirationRateInterpretation($0, bundle: bundle) }),
        explanation: String(localized: "Respiration rate estimated from the HF peak frequency (respiratory sinus arrhythmia). During sleep, 12–16 breaths/min is typical. Rates below 10 during deep relaxation are normal. Elevated rates (>18) during rest are unusual and typically reflect arousal, illness, or physical exertion within the last few minutes — context-sensitive.", bundle: bundle),
        interpretation: respirationRateInterpretation(resp, bundle: bundle)
    )
}

/// "Elevated" starts above 18, where the row's explanation calls a resting
/// rate unusual; 16–18 is the upper end of rest.
private func respirationRateInterpretation(_ resp: Double, bundle: Bundle) -> String {
    if resp < 16 { return String(localized: "Normal range for rest/sleep", bundle: bundle) }
    if resp <= 18 { return String(localized: "Slightly elevated", bundle: bundle) }
    return String(localized: "Elevated — context-sensitive; check for arousal, recent activity, or illness", bundle: bundle)
}

/// The direction comes from the shared trend verdict over these sessions and
/// tonight, the rule every trend surface uses, not from tonight's distance to
/// the average in milliseconds.
private func lastSevenTrendText(rmssd: Double, recent: [Double], movement: TrendVerdict.Movement, bundle: Bundle) -> String {
    let avg = recent.reduce(0, +) / Double(recent.count)
    let diff = rmssd - avg
    let trendVerdict = switch movement {
    case .up: String(localized: "Across these sessions, your RMSSD is trending up.", bundle: bundle)
    case .down: String(localized: "Across these sessions, your RMSSD is trending down.", bundle: bundle)
    case .flat, .insufficient: String(localized: "Across these sessions, your RMSSD is holding steady.", bundle: bundle)
    }
    // Labelled a SHORT-WINDOW trend, not "your average"/"baseline":
    // the recovery score's baseline is the 60-day geometric ln(RMSSD)
    // mean on the score page. This 7-session arithmetic mean must not
    // read as if it were the score baseline.
    let trendText = String(
        localized: "Your RMSSD today (\(String(format: "%.1f", locale: LanguageManager.appLocale, rmssd)) ms) is \(String(format: "%+.1f", locale: LanguageManager.appLocale, diff)) ms relative to your last \(recent.count) sessions (\(String(format: "%.1f", locale: LanguageManager.appLocale, avg)) ms). This short-window trend is separate from the 60-day baseline your recovery score uses. \(trendVerdict)",
        bundle: bundle
    )
    return trendText
}

private func interpretRMSSD(_ rmssd: Double, session _: HRVSession) -> String {
    let bundle = LanguageManager.appBundle
    if rmssd > 80 { return String(localized: "Above 80 ms", bundle: bundle) }
    if rmssd > 50 { return String(localized: "50–80 ms", bundle: bundle) }
    if rmssd > 30 { return String(localized: "30–50 ms", bundle: bundle) }
    if rmssd > 15 { return String(localized: "15–30 ms", bundle: bundle) }
    return String(localized: "Below 15 ms", bundle: bundle)
}

private func interpretSDNN(_ sdnn: Double) -> String {
    let bundle = LanguageManager.appBundle
    if sdnn > 100 { return String(localized: "Above 100 ms", bundle: bundle) }
    if sdnn > 60 { return String(localized: "60–100 ms", bundle: bundle) }
    if sdnn > 30 { return String(localized: "30–60 ms", bundle: bundle) }
    return String(localized: "Below 30 ms", bundle: bundle)
}

private func interpretMeanHR(_ hr: Double) -> String {
    let bundle = LanguageManager.appBundle
    if hr < 50 { return String(localized: "Below 50 bpm", bundle: bundle) }
    if hr < 60 { return String(localized: "50–60 bpm", bundle: bundle) }
    if hr < 70 { return String(localized: "60–70 bpm", bundle: bundle) }
    return String(localized: "Above 70 bpm during sleep — elevated relative to typical sleep values", bundle: bundle)
}

private func interpretPNN50(_ pnn50: Double) -> String {
    let bundle = LanguageManager.appBundle
    if pnn50 > 30 { return String(localized: "Above 30%", bundle: bundle) }
    if pnn50 > 15 { return String(localized: "15–30%", bundle: bundle) }
    if pnn50 > 5 { return String(localized: "5–15%", bundle: bundle) }
    return String(localized: "Below 5%", bundle: bundle)
}

/// Bands on the same 0.75–1.0 reference range the row's explanation states.
private func interpretDFAAlpha1(_ a1: Double) -> String {
    let bundle = LanguageManager.appBundle
    if a1 < 0.75 { return String(localized: "Below 0.75 — below the reference range (common in deep sleep)", bundle: bundle) }
    if a1 <= 1.0 { return String(localized: "0.75–1.0 — within the reference range", bundle: bundle) }
    if a1 < 1.2 { return String(localized: "1.0–1.2 — slightly above the reference range", bundle: bundle) }
    return String(localized: "Above 1.2 — above the reference range", bundle: bundle)
}
