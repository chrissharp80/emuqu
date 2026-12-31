// The recovery report's last page: how its numbers were produced
// (`RecoveryReportMethodology`), drawn as wrapped plain text so a reader or an
// AI tool given only the PDF can interpret the report.

import Foundation
import PDFKit
import UIKit

/// Draws the methodology page with the generator's config, footer and
/// section heading. Built on demand by the generator and holds no state of
/// its own, like `ReportSectionRenderer`.
struct ReportMethodologyPageRenderer {
    let generator: PDFReportGenerator

    private var config: PDFReportGenerator.Config { generator.config }

    func draw(
        _ inputs: PDFReportGenerator.ReportInputs,
        pageNumber: inout Int,
        in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) {
        PDFReadingDirection.beginPage(context)
        var y = drawMethodologyTitle(pageRect: pageRect)
        for section in RecoveryReportMethodology.sections(methodologyInputs(inputs)) {
            y = drawMethodologySection(section, y: y, pageNumber: &pageNumber, in: context, pageRect: pageRect)
        }
        generator.sections.drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
        pageNumber += 1
    }

    func methodologyInputs(_ inputs: PDFReportGenerator.ReportInputs) -> RecoveryReportMethodology.MethodologyInputs {
        RecoveryReportMethodology.MethodologyInputs(
            breakdown: inputs.scoreBreakdown,
            loadAdvice: generator.adviceAssessment(inputs),
            windowReason: inputs.result.displayWindowSelectionReason,
            windowRMSSD: inputs.result.timeDomain.rmssd,
            distribution: nightRMSSDSpread(inputs),
            baseline: inputs.baselineStats,
            sleepTargetHours: generator.settingsProvider().typicalSleepHours
        )
    }

    /// The night's RMSSD spread over the sleep window the Overnight screen
    /// uses; nil without beat-by-beat data.
    private func nightRMSSDSpread(_ inputs: PDFReportGenerator.ReportInputs) -> OvernightHRVDistribution? {
        guard inputs.hasRawData, let series = inputs.series else { return nil }
        let window = OvernightPeakHRV.sleepWindowMs(
            series: series, sessionStart: inputs.session.startDate,
            healthKit: OvernightPeakHRV.envelope(start: inputs.sleepData?.sleepStart, end: inputs.sleepData?.sleepEnd),
            stored: (inputs.session.sleepStartMs, inputs.session.sleepEndMs)
        )
        let samples = OvernightPeakHRV.rollingRMSSD(points: series.points, flags: inputs.artifactFlags)
        return OvernightHRVDistribution.rmssdSpreadAcrossSleep(from: samples, sleepWindowMs: window)
    }

    private func drawMethodologyTitle(pageRect: CGRect) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: config.titleFont, .foregroundColor: UIColor.black]
        let title = RecoveryReportMethodology.title()
        let width = pageRect.width - config.margins.left - config.margins.right
        let height = methodologyTextHeight(title, attributes: attributes, width: width)
        title.pdfDraw(in: CGRect(x: config.margins.left, y: config.margins.top, width: width, height: height), withAttributes: attributes)
        return config.margins.top + height + 12
    }

    private func drawMethodologySection(
        _ section: RecoveryReportMethodology.MethodologySection, y: CGFloat,
        pageNumber: inout Int, in context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        let firstLine = section.sectionLines.first.map { methodologyLineHeight($0, pageRect: pageRect) } ?? 0
        var y = generator.sections.ensureSpace(needed: 20 + firstLine, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        y = generator.drawSectionHeading(section.sectionHeading, yPosition: y, pageRect: pageRect)
        for line in section.sectionLines {
            let height = methodologyLineHeight(line, pageRect: pageRect)
            y = generator.sections.ensureSpace(needed: height, y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
            y = drawMethodologyLine(line, height: height, y: y, pageRect: pageRect)
        }
        return y + 8
    }

    private func drawMethodologyLine(_ line: String, height: CGFloat, y: CGFloat, pageRect: CGRect) -> CGFloat {
        let width = pageRect.width - config.margins.left - config.margins.right
        line.pdfDraw(in: CGRect(x: config.margins.left, y: y, width: width, height: height), withAttributes: methodologyBodyAttributes)
        return y + height + 3
    }

    private func methodologyLineHeight(_ line: String, pageRect: CGRect) -> CGFloat {
        let width = pageRect.width - config.margins.left - config.margins.right
        return methodologyTextHeight(line, attributes: methodologyBodyAttributes, width: width)
    }

    private var methodologyBodyAttributes: [NSAttributedString.Key: Any] {
        [.font: config.bodyFont, .foregroundColor: UIColor.darkGray]
    }

    private func methodologyTextHeight(_ text: String, attributes: [NSAttributedString.Key: Any], width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil
        ).height)
    }
}
