// The metric sections (time domain, frequency domain, nonlinear, ANS, quality) and
// the analysis-window card, with the grid rows each one prints.

import Foundation
import UIKit

extension ReportSectionRenderer {
    func drawTimeDomainSection(_ result: HRVAnalysisResult, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Time Domain HRV", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(timeDomainGridMetrics(result), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawFrequencyDomainSection(_ fd: FrequencyDomainMetrics, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Frequency Domain HRV", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(frequencyGridMetrics(fd), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawNonlinearSection(_ result: HRVAnalysisResult, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Nonlinear HRV", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(nonlinearGridMetrics(result), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawANSSection(_ ans: ANSMetrics, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "ANS Indexes", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(ansGridMetrics(ans), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawQualitySection(_ result: HRVAnalysisResult, session: HRVSession, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Data Quality", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(qualityGridMetrics(result, session: session), yPosition: y, pageRect: pageRect)
        drawQualityNote(y: y, pageRect: pageRect)
        return y + 30
    }

    /// The window caveat, printed under the grid so the numbers above are not
    /// read as whole-session figures.
    private func drawQualityNote(y: CGFloat, pageRect: CGRect) {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        // Add explanatory note
        let noteAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        let noteText = String(localized: "Note: HRV metrics are calculated from a short analysis window selected for optimal data quality, not the full recording.", bundle: LanguageManager.appBundle)
        let noteRect = CGRect(x: config.margins.left, y: y + 4, width: contentWidth, height: 24)
        noteText.pdfDraw(in: noteRect, withAttributes: noteAttr)
    }

    func drawWindowSelectionSection(result: HRVAnalysisResult, series: RRSeries, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Analysis Window", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        let cardHeight: CGFloat = 70
        drawWindowCardBackground(y: y, height: cardHeight, contentWidth: contentWidth)
        var infoY = y + 10
        infoY = drawWindowTimeRange(result: result, series: series, infoY: infoY)
        infoY = drawWindowStats(result: result, infoY: infoY)
        drawWindowSelectionReason(result: result, infoY: infoY, contentWidth: contentWidth)
        return y + cardHeight + 10
    }

    private func drawWindowCardBackground(y: CGFloat, height: CGFloat, contentWidth: CGFloat) {
        let cardRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: height)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: cardRect, cornerRadius: 8).fill()
    }

    /// The window's clock times, read off the series' wall clock as the
    /// Overnight screen reads them, and its length.
    private func drawWindowTimeRange(result: HRVAnalysisResult, series: RRSeries, infoY: CGFloat) -> CGFloat {
        var infoY = infoY
        // Time range
        if let startMs = result.windowStartMs, let endMs = result.windowEndMs {
            let clock = LocalizedDateFormat.formatter(template: "jmm")
            let start = clock.string(from: series.wallClockTime(forTMs: startMs))
            let end = clock.string(from: series.wallClockTime(forTMs: endMs))
            let timeStr = "\(start) – \(end) (\(formatDurationMs(endMs - startMs)))"
            let timeAttr: [NSAttributedString.Key: Any] = [
                .font: config.bodyFont,
                .foregroundColor: UIColor.black
            ]
            String(localized: "Time Range: ", bundle: LanguageManager.appBundle).pdfDraw(at: CGPoint(x: config.margins.left + 10, y: infoY), withAttributes: [
                .font: config.captionFont,
                .foregroundColor: UIColor.gray
            ])
            timeStr.pdfDraw(at: CGPoint(x: config.margins.left + 70, y: infoY), withAttributes: timeAttr)
            infoY += 16
        }
        return infoY
    }

    /// Window mean HR and its stability, side by side in reading order.
    private func drawWindowStats(result: HRVAnalysisResult, infoY: CGFloat) -> CGFloat {
        var statsX = config.margins.left + 10
        statsX = drawWindowMeanHR(result: result, x: statsX, y: infoY)
        drawWindowStability(result: result, x: statsX, y: infoY)
        return infoY + 16
    }

    private func drawWindowMeanHR(result: HRVAnalysisResult, x: CGFloat, y infoY: CGFloat) -> CGFloat {
        var statsX = x
        if let meanHR = result.windowMeanHR {
            let hrStr = String(localized: "Window HR: \(String(format: "%.0f", locale: LanguageManager.appLocale, meanHR)) bpm", bundle: LanguageManager.appBundle)
            hrStr.pdfDraw(at: CGPoint(x: statsX, y: infoY), withAttributes: [
                .font: config.captionFont,
                .foregroundColor: UIColor.darkGray
            ])
            statsX += 100
        }
        return statsX
    }

    private func drawWindowStability(result: HRVAnalysisResult, x statsX: CGFloat, y infoY: CGFloat) {
        if let stability = result.windowHRStability {
            let stabilityLabel = stabilityLabelFor(stability)
            let stabStr = String(localized: "Stability: \(stabilityLabel) (CV: \(String(format: "%.2f", locale: LanguageManager.appLocale, stability)))", bundle: LanguageManager.appBundle)
            stabStr.pdfDraw(at: CGPoint(x: statsX, y: infoY), withAttributes: [
                .font: config.captionFont,
                .foregroundColor: stabilityColorFor(stability)
            ])
        }
    }

    private func drawWindowSelectionReason(result: HRVAnalysisResult, infoY: CGFloat, contentWidth: CGFloat) {
        // Selection reason, in the app's language
        if let reason = result.displayWindowSelectionReason, !reason.isEmpty {
            let reasonAttr: [NSAttributedString.Key: Any] = [
                .font: config.captionFont,
                .foregroundColor: UIColor.darkGray
            ]
            let reasonRect = CGRect(x: config.margins.left + 10, y: infoY, width: contentWidth - 20, height: 24)
            reason.pdfDraw(in: reasonRect, withAttributes: reasonAttr)
        }
    }

    func formatDurationMs(_ ms: Int64) -> String {
        PDFDurationText.minutesSeconds(Int(clamping: ms / 1000))
    }

    func stabilityLabelFor(_ cv: Double) -> String {
        let bundle = LanguageManager.appBundle
        if cv < 0.03 { return String(localized: "Excellent", bundle: bundle) }
        if cv < 0.05 { return String(localized: "Good", bundle: bundle) }
        if cv < 0.08 { return String(localized: "Fair", bundle: bundle) }
        return String(localized: "Variable", bundle: bundle)
    }

    func stabilityColorFor(_ cv: Double) -> UIColor {
        if cv < 0.03 { return config.secondaryColor }
        if cv < 0.05 { return config.primaryColor }
        if cv < 0.08 { return UIColor.orange }
        return config.accentColor
    }
}

/// The grid rows, as data. Which rows appear depends on what the analysis
/// produced, so the omissions live here rather than inside the drawing.
private func frequencyGridMetrics(_ fd: FrequencyDomainMetrics) -> [(String, String)] {
    var metrics: [(String, String)] = []

    if let vlf = fd.vlf {
        metrics.append(("VLF", String(format: "%.0f ms²", locale: LanguageManager.appLocale, vlf)))
    }
    metrics.append(("LF", String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.lf)))
    metrics.append(("HF", String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.hf)))
    if let ratio = fd.lfHfRatio {
        metrics.append(("LF/HF", String(format: "%.2f", locale: LanguageManager.appLocale, ratio)))
    }
    metrics.append((String(localized: "Total", bundle: LanguageManager.appBundle), String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.totalPower)))
    if let lfNu = fd.lfNu, let hfNu = fd.hfNu {
        metrics.append(("LF n.u.", String(format: "%.1f%%", locale: LanguageManager.appLocale, lfNu)))
        metrics.append(("HF n.u.", String(format: "%.1f%%", locale: LanguageManager.appLocale, hfNu)))
    }
    return metrics
}

/// The grid rows, as data. Each metric the result holds as an estimate is
/// marked as one; the triangular index appears only when the analysis made it.
private func timeDomainGridMetrics(_ result: HRVAnalysisResult) -> [(String, String)] {
    let td = result.timeDomain
    var metrics = [
        (String(localized: "Mean NN", bundle: LanguageManager.appBundle), String(format: "%.1f ms", locale: LanguageManager.appLocale, td.meanRR)),
        ("SDNN", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, td.sdnn), for: .sdnn)),
        ("RMSSD", String(format: "%.1f ms", locale: LanguageManager.appLocale, td.rmssd)),
        ("pNN50", result.markingEstimate(String(format: "%.1f%%", locale: LanguageManager.appLocale, td.pnn50), for: .pnn50)),
        (String(localized: "Mean HR", bundle: LanguageManager.appBundle), String(format: "%.0f bpm", locale: LanguageManager.appLocale, td.meanHR)),
        ("SDSD", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, td.sdsd), for: .sdsd))
    ]
    if let tri = td.triangularIndex {
        metrics.append(("HRV TI", String(format: "%.1f", locale: LanguageManager.appLocale, tri)))
    }
    return metrics
}

/// The grid rows, as data. SD1/SD2 are always present, marked when they are
/// estimates; the entropies and DFA exponents only appear when the analysis
/// produced them.
private func nonlinearGridMetrics(_ result: HRVAnalysisResult) -> [(String, String)] {
    let nl = result.nonlinear
    var metrics: [(String, String)] = [
        ("SD1", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, nl.sd1), for: .sd1)),
        ("SD2", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, nl.sd2), for: .sd2)),
        ("SD1/SD2", result.markingEstimate(String(format: "%.3f", locale: LanguageManager.appLocale, nl.sd1Sd2Ratio), for: .sd1Sd2Ratio))
    ]

    if let approxEntropy = nl.approxEntropy {
        metrics.append(("ApEn", String(format: "%.3f", locale: LanguageManager.appLocale, approxEntropy)))
    }
    if let sampleEntropy = nl.sampleEntropy {
        metrics.append(("SampEn", String(format: "%.3f", locale: LanguageManager.appLocale, sampleEntropy)))
    }
    if let a1 = nl.dfaAlpha1 {
        metrics.append(("DFA α1", String(format: "%.3f", locale: LanguageManager.appLocale, a1)))
    }
    if let a2 = nl.dfaAlpha2 {
        metrics.append(("DFA α2", String(format: "%.3f", locale: LanguageManager.appLocale, a2)))
    }
    return metrics
}

/// The grid rows, as data. Which rows appear depends on what the analysis
/// produced, so the omissions live here rather than inside the drawing.
private func ansGridMetrics(_ ans: ANSMetrics) -> [(String, String)] {
    var metrics: [(String, String)] = []

    if let stressIndex = ans.stressIndex {
        metrics.append((String(localized: "Stress Index", bundle: LanguageManager.appBundle), String(format: "%.1f", locale: LanguageManager.appLocale, stressIndex)))
    }
    if let pns = ans.pnsIndex {
        metrics.append((String(localized: "PNS Index", bundle: LanguageManager.appBundle), String(format: "%+.2f", locale: LanguageManager.appLocale, pns)))
    }
    if let sns = ans.snsIndex {
        metrics.append((String(localized: "SNS Index", bundle: LanguageManager.appBundle), String(format: "%+.2f", locale: LanguageManager.appLocale, sns)))
    }
    if let readiness = ans.readinessScore {
        metrics.append((String(localized: "HRV Readiness", bundle: LanguageManager.appBundle), String(format: "%.1f/10", locale: LanguageManager.appLocale, readiness)))
    }
    if let resp = ans.respirationRate {
        metrics.append((String(localized: "Resp Rate", bundle: LanguageManager.appBundle), String(format: "%.1f/min", locale: LanguageManager.appLocale, resp)))
    }
    return metrics
}

private func qualityGridMetrics(_ result: HRVAnalysisResult, session: HRVSession) -> [(String, String)] {
    // Calculate window duration for context
    let windowDurationMs = result.windowEndMs.map { end in
        result.windowStartMs.map { start in end - start } ?? 0
    } ?? 0
    let windowDurationMin = Double(windowDurationMs) / 60000.0
    let windowDurationStr = windowDurationMin > 0
        ? String(localized: "\(windowDurationMin, specifier: "%.1f") min", bundle: LanguageManager.appBundle)
        : "—"

    let metrics: [(String, String)] = [
        (String(localized: "Recorded Beats", bundle: LanguageManager.appBundle), "\(session.rrSeries?.points.count ?? 0)"),
        (String(localized: "Analysis Window", bundle: LanguageManager.appBundle), windowDurationStr),
        (String(localized: "Window Beats", bundle: LanguageManager.appBundle), result.cleanBeatCountText),
        (String(localized: "Artifacts", bundle: LanguageManager.appBundle), String(format: "%.1f%%", locale: LanguageManager.appLocale, result.artifactPercentage))
    ]
    return metrics
}
