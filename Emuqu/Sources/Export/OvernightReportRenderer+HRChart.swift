// The overnight heart-rate chart: the HR curve with its grid and axes, the analysis
// window band and its legend.

import Foundation
import UIKit

extension OvernightReportRenderer {
    /// The overnight HR trace: a downsampled curve over a shaded band marking
    /// the window the analysis actually ran on.
    func drawOvernightHRChart(
        series: RRSeries,
        result: HRVAnalysisResult,
        yPosition: CGFloat,
        in _: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Overnight Heart Rate", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        let graphHeight: CGFloat = 100
        let xAxisHeight: CGFloat = 18
        let graphRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: graphHeight)
        let emptyHeight = y + graphHeight + xAxisHeight + 15

        UIColor(white: 0.98, alpha: 1.0).setFill()
        UIBezierPath(rect: graphRect).fill()

        guard drawOvernightHRBody(series: series, result: result, in: graphRect) else { return emptyHeight }
        drawOvernightWindowLegend(in: graphRect, xAxisHeight: xAxisHeight)
        return y + graphHeight + xAxisHeight + 20
    }

    /// Everything inside the chart frame. False means there was not enough of a
    /// night to plot, and the caller should reserve the space and move on.
    private func drawOvernightHRBody(series: RRSeries, result: HRVAnalysisResult, in graphRect: CGRect) -> Bool {
        let points = series.points
        guard points.count > 10 else { return false }
        let hrData = overnightHRSamples(points: points)
        guard !hrData.isEmpty else { return false }

        let minHR = hrData.map(\.1).min() ?? 50
        let maxHR = hrData.map(\.1).max() ?? 100
        let range = max(maxHR - minHR, 10)

        drawOvernightHRGrid(in: graphRect, minHR: minHR, maxHR: maxHR, range: range)
        drawOvernightAnalysisWindow(result: result, pointCount: points.count, in: graphRect)
        let breaks = TimeDomainAnalyzer.beatsNotAdjacentToPrevious(in: points, range: points.indices)
        drawOvernightHRCurve(hrData, pointCount: points.count, breaks: breaks, in: graphRect, minHR: minHR, range: range)
        // Border
        UIColor.lightGray.setStroke()
        UIBezierPath(rect: graphRect).stroke()
        drawOvernightHRAxisLabels(in: graphRect, minHR: minHR, maxHR: maxHR)
        return drawOvernightTimeAxis(series: series, in: graphRect)
    }

    /// The shaded band showing which stretch of the night the analysis used.
    private func drawOvernightAnalysisWindow(result: HRVAnalysisResult, pointCount: Int, in graphRect: CGRect) {
        let graphHeight = graphRect.height
        // Mark analysis window
        let windowStartPct = CGFloat(result.windowStart) / CGFloat(pointCount)
        let windowEndPct = CGFloat(result.windowEnd) / CGFloat(pointCount)
        let windowRect = CGRect(
            x: graphRect.minX + windowStartPct * graphRect.width,
            y: graphRect.minY,
            width: (windowEndPct - windowStartPct) * graphRect.width,
            height: graphHeight
        )
        config.primaryColor.withAlphaComponent(0.1).setFill()
        UIBezierPath(rect: windowRect).fill()
    }

    private func drawOvernightHRCurve(
        _ hrData: [(Int, Double)],
        pointCount: Int,
        breaks: Set<Int>,
        in graphRect: CGRect,
        minHR: Double,
        range: Double
    ) {
        let path = overnightHRPath(hrData, pointCount: pointCount, breaks: breaks, in: graphRect, minHR: minHR, range: range)
        config.accentColor.setStroke()
        path.lineWidth = 1.0
        path.stroke()
    }

    /// Shared styling for every label hung off this chart.
    private var overnightChartLabelAttributes: [NSAttributedString.Key: Any] {
        [.font: config.captionFont, .foregroundColor: UIColor.gray]
    }

    private func drawOvernightHRAxisLabels(in graphRect: CGRect, minHR: Double, maxHR: Double) {
        let labelAttributes = overnightChartLabelAttributes
        String(format: "%.0f", locale: LanguageManager.appLocale, maxHR).pdfDraw(at: CGPoint(x: graphRect.maxX + 3, y: graphRect.minY), withAttributes: labelAttributes)
        String(format: "%.0f", locale: LanguageManager.appLocale, minHR).pdfDraw(at: CGPoint(x: graphRect.maxX + 3, y: graphRect.maxY - 10), withAttributes: labelAttributes)
        String(localized: "bpm", bundle: LanguageManager.appBundle).pdfDraw(at: CGPoint(x: graphRect.maxX + 3, y: graphRect.midY - 5), withAttributes: labelAttributes)
    }

    /// Five evenly-spaced clock times under the chart. The curve places beat
    /// k at k / count of the width, so each label reads the beat drawn above
    /// it, on the series' wall clock. Returns false for an empty series.
    private func drawOvernightTimeAxis(series: RRSeries, in graphRect: CGRect) -> Bool {
        let points = series.points
        let xAxisY = graphRect.maxY + 3
        guard !points.isEmpty else { return false }
        let timeFormatter = LocalizedDateFormat.formatter(template: "jmm")
        for i in 0 ..< 5 {
            let fraction = CGFloat(i) / 4
            let index = min(points.count - 1, Int(fraction * CGFloat(points.count)))
            let actualTime = series.wallClockTime(forTMs: points[index].t_ms)
            drawOvernightTimeLabel(timeFormatter.string(from: actualTime),
                                   fraction: fraction, index: i, of: 5,
                                   in: graphRect, y: xAxisY)
        }
        return true
    }

    /// First label flushes left, last flushes right, the rest centre on their
    /// tick — otherwise the outer two hang off the chart.
    private func drawOvernightTimeLabel(
        _ timeStr: String,
        fraction: CGFloat,
        index: Int,
        of labelCount: Int,
        in graphRect: CGRect,
        y xAxisY: CGFloat
    ) {
        let labelAttributes = overnightChartLabelAttributes
        let labelSize = timeStr.size(withAttributes: labelAttributes)
        let labelX: CGFloat
        if index == 0 {
            labelX = graphRect.minX
        } else if index == labelCount - 1 {
            labelX = graphRect.maxX - labelSize.width
        } else {
            labelX = graphRect.minX + fraction * graphRect.width - labelSize.width / 2
        }
        timeStr.pdfDraw(at: CGPoint(x: labelX, y: xAxisY), withAttributes: labelAttributes)
    }

    private func drawOvernightWindowLegend(in graphRect: CGRect, xAxisHeight: CGFloat) {
        let labelAttributes = overnightChartLabelAttributes
        // Legend for analysis window (moved down to account for x-axis labels)
        let legendY = graphRect.maxY + xAxisHeight + 2
        config.primaryColor.withAlphaComponent(0.3).setFill()
        UIBezierPath(rect: CGRect(x: config.margins.left, y: legendY, width: 12, height: 8)).fill()
        String(localized: "Analysis Window", bundle: LanguageManager.appBundle).pdfDraw(at: CGPoint(x: config.margins.left + 16, y: legendY - 2), withAttributes: labelAttributes)
    }
}

/// About 500 beats spread evenly over the night (every count/500-th beat,
/// at least every beat), artifacts dropped, converted to bpm.
private func overnightHRSamples(points: [RRPoint]) -> [(Int, Double)] {
    // Compute HR values with downsampling for display
    // Filter out artifact values (RR < 300ms or > 2000ms)
    let sampleStep = max(1, points.count / 500)
    var hrData: [(Int, Double)] = []
    for i in stride(from: 0, to: points.count, by: sampleStep) {
        let rr = points[i].rr_ms
        guard rr >= 300, rr <= 2000 else { continue }
        let hr = 60000.0 / Double(rr)
        hrData.append((i, hr))
    }
    return hrData
}

/// The vertical position of `hr` in the chart. The grid and the trace share
/// it, so a grid line sits at the bpm the trace reads there.
private func overnightHRY(_ hr: Double, in graphRect: CGRect, minHR: Double, range: Double) -> CGFloat {
    let normalized = (hr - minHR) / range
    return graphRect.maxY - CGFloat(normalized) * graphRect.height * 0.9 - 5
}

/// Grid lines every 10 bpm, starting at the first multiple of ten at or
/// above the lowest reading so none falls below the chart.
private func drawOvernightHRGrid(in graphRect: CGRect, minHR: Double, maxHR: Double, range: Double) {
    UIColor(white: 0.9, alpha: 1.0).setStroke()
    for hrLine in stride(from: Int((minHR / 10).rounded(.up)) * 10, through: Int(maxHR), by: 10) {
        let lineY = overnightHRY(Double(hrLine), in: graphRect, minHR: minHR, range: range)
        let linePath = UIBezierPath()
        linePath.move(to: CGPoint(x: graphRect.minX, y: lineY))
        linePath.addLine(to: CGPoint(x: graphRect.maxX, y: lineY))
        linePath.lineWidth = 0.5
        linePath.stroke()
    }
}

/// The trace, lifted wherever a recording break (`breaks`, beat indices
/// that follow one) lies between two plotted beats, so no line joins beats
/// either side of a hole.
private func overnightHRPath(
    _ hrData: [(Int, Double)],
    pointCount: Int,
    breaks: Set<Int>,
    in graphRect: CGRect,
    minHR: Double,
    range: Double
) -> UIBezierPath {
    let path = UIBezierPath()
    var previous: Int?
    let xScale = graphRect.width / CGFloat(pointCount)
    for (idx, hr) in hrData {
        let point = CGPoint(x: graphRect.minX + CGFloat(idx) * xScale, y: overnightHRY(hr, in: graphRect, minHR: minHR, range: range))
        let lifted = previous.map { breakLies(in: breaks, after: $0, through: idx) } ?? true
        if lifted { path.move(to: point) } else { path.addLine(to: point) }
        previous = idx
    }
    return path
}

/// Whether a beat in `breaks` lies in `previous + 1 ... index`.
private func breakLies(in breaks: Set<Int>, after previous: Int, through index: Int) -> Bool {
    breaks.contains { $0 > previous && $0 <= index }
}
