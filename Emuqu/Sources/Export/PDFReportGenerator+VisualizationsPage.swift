// Page 2: the overnight heart-rate chart, Poincare plot, PSD and tachogram
// for the report's RR series, then data quality and the analysis window.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
    /// Draw Page 2: visualizations (overnight HR chart, Poincare, PSD, tachogram)
    /// for the report's RR series. The six blocks are taller together than one
    /// page, so each after the first makes room for its own height first
    /// (`ensureSpace`) and continues on a new page when it would reach the
    /// footer.
    @discardableResult
    func drawPage2_Visualizations(
        _ inputs: ReportInputs,
        series: RRSeries,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        PDFReadingDirection.beginPage(context)
        var y = config.margins.top
        y = overnight.drawOvernightHRChart(series: series, result: inputs.result, yPosition: y, in: context, pageRect: pageRect)
        y = sections.ensureSpace(needed: 220, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawPoincarePlot(series: series, flags: inputs.artifactFlags, result: inputs.result, yPosition: y, in: context, pageRect: pageRect)

        if let fd = inputs.result.frequencyDomain {
            let window = inputs.result.windowStart ..< max(inputs.result.windowStart, inputs.result.windowEnd)
            y = sections.ensureSpace(needed: 150, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = sections.drawPSDGraph(series: series, flags: inputs.artifactFlags, fd: fd, window: window, yPosition: y, in: context, pageRect: pageRect)
        }

        y = sections.ensureSpace(needed: 115, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawTachogram(series: series, flags: inputs.artifactFlags, result: inputs.result, yPosition: y, in: context, pageRect: pageRect)
        y = drawQualityAndWindow(inputs, series: series, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        sections.drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
        pageNumber += 1
        return y
    }

    /// The Data Quality block and, when the result has window info, the
    /// Analysis Window card, each after making room for its height.
    private func drawQualityAndWindow(
        _ inputs: ReportInputs, series: RRSeries, y: CGFloat, pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        var y = sections.ensureSpace(needed: 78, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = sections.drawQualitySection(inputs.result, session: inputs.session, yPosition: y, in: context, pageRect: pageRect)
        guard inputs.result.windowStartMs != nil || inputs.result.windowSelectionReason != nil else { return y }
        y = sections.ensureSpace(needed: 100, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        return sections.drawWindowSelectionSection(result: inputs.result, series: series, yPosition: y, in: context, pageRect: pageRect)
    }
}
