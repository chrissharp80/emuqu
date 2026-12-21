import Foundation
import PDFKit
import UIKit

/// Draws the clinical deep-dive pages of the PDF report: HRV, sleep, training
/// and vitals analysis.
///
/// Needs exactly two members of `PDFReportGenerator`: the report config and
/// the page-break helper. Nothing about the deep-dive pages reaches into the
/// generator's drawing state.
///
/// Holds its owner strongly and is built on demand by the generator — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
struct DeepDiveReportRenderer {
    let generator: PDFReportGenerator

    var config: PDFReportGenerator.Config { generator.config }

    func ensureSpace(
        needed: CGFloat, y: CGFloat, pageNumber: inout Int,
        context: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        generator.sections.ensureSpace(
            needed: needed, y: y, pageNumber: &pageNumber,
            context: context, pageRect: pageRect
        )
    }
}

// MARK: - The metric row every page prints, and text layout: section and subsection titles,
// auto-paginating wrapped text, and the metric block (name, value, explanation, reading)

extension DeepDiveReportRenderer {
    /// One row of a deep-dive metric table: what it is, what it read, what it
    /// means, and how to read this particular value.
    ///
    /// The four metric sections would otherwise each inline 5-7 identical
    /// `drawMetricWithExplanation(...)` calls. Describing a row as data and
    /// drawing it in one place is what the spec means by "side effects isolated
    /// at boundaries; the core is pure logic": the rows are pure functions with
    /// no graphics context in sight, and the drawing is a single loop.
    struct DeepDiveMetric {
        let name: String
        let value: String
        let explanation: String
        /// Optional: some rows are self-explanatory and carry no reading.
        let interpretation: String?
    }

    /// Section title for deep-dive pages (larger than subsection headings)
    func drawDeepDiveSectionTitle(_ text: String, yPosition: CGFloat, pageRect: CGRect) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 16, weight: .bold),
            .foregroundColor: config.primaryColor
        ]
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        text.pdfDraw(in: CGRect(x: config.margins.left, y: yPosition, width: contentWidth, height: 22), withAttributes: attributes)

        // Underline
        let lineY = yPosition + 24
        config.primaryColor.withAlphaComponent(0.3).setStroke()
        let path = UIBezierPath()
        path.move(to: CGPoint(x: config.margins.left, y: lineY))
        path.addLine(to: CGPoint(x: config.margins.left + contentWidth, y: lineY))
        path.lineWidth = 0.5
        path.stroke()

        return lineY + 8
    }

    /// Subsection heading (smaller)
    func drawSubsectionHeading(_ text: String, yPosition: CGFloat, pageRect _: CGRect) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: UIColor.darkGray
        ]
        text.pdfDraw(at: CGPoint(x: config.margins.left, y: yPosition), withAttributes: attributes)
        return yPosition + 16
    }

    /// Text style for drawWrappedText
    enum TextStyle {
        case explanation // Gray italic context
        case body // Normal dark text
    }

    /// Draw wrapped text that auto-paginates.
    func drawWrappedText(
        _ text: String,
        style: TextStyle,
        y: CGFloat,
        contentWidth: CGFloat,
        pageNumber: inout Int,
        context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let attributed = NSAttributedString(string: text, attributes: wrappedTextAttributes(for: style))
        let boundingRect = attributed.boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let textHeight = ceil(boundingRect.height) + 4
        let currentY = ensureSpace(needed: wholeBlock(textHeight, pageRect: pageRect), y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        attributed.pdfDraw(in: CGRect(x: config.margins.left, y: currentY, width: contentWidth, height: textHeight))
        return currentY + textHeight + 4
    }

    /// The space a block asks for: all of it, so a block that does not fit
    /// starts on a new page instead of running past the footer. Only a block
    /// taller than a whole page is capped, since no break would help it.
    private func wholeBlock(_ height: CGFloat, pageRect: CGRect) -> CGFloat {
        let usable = pageRect.height - config.margins.top - config.margins.bottom - 20
        return min(height, usable)
    }

    /// Draw a single metric with full explanation and optional interpretation.
    func drawMetricWithExplanation(
        _ metric: DeepDiveMetric,
        y: CGFloat,
        contentWidth: CGFloat,
        pageNumber: inout Int,
        context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        // Measured with the attributes and width they are drawn at, so the
        // reserved block and the drawn text agree.
        let explanation = metricExplanationText(metric.explanation)
        let explainHeight = wrappedTextHeight(explanation, width: contentWidth - 8)
        let interpretation = metric.interpretation.map(metricInterpretationText)
        let interpHeight = interpretation.map { wrappedTextHeight($0, width: contentWidth - 8) } ?? 0
        let totalHeight = 15 + explainHeight + 6 + interpHeight + 4
        var currentY = ensureSpace(needed: wholeBlock(totalHeight, pageRect: pageRect), y: y, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        currentY = drawMetricNameAndValue(name: metric.name, value: metric.value, y: currentY, contentWidth: contentWidth)
        currentY = drawMetricText(explanation, y: currentY, contentWidth: contentWidth, height: explainHeight) + 6
        if let interpretation {
            currentY = drawMetricText(interpretation, y: currentY, contentWidth: contentWidth, height: interpHeight)
        }
        return currentY + 4
    }

    /// Name first, then its value, in reading order.
    private func drawMetricNameAndValue(name: String, value: String, y: CGFloat, contentWidth: CGFloat) -> CGFloat {
        let nameAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: UIColor.black
        ]
        let valueAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .bold),
            .foregroundColor: config.primaryColor
        ]
        let nameWidth = name.size(withAttributes: nameAttr).width
        let nameX = config.margins.left + 4
        name.pdfDraw(at: CGPoint(x: nameX, y: y), withAttributes: nameAttr)
        value.pdfDraw(at: CGPoint(x: nameX + nameWidth + 8, y: y), withAttributes: valueAttr)
        return y + 15
    }

    /// A measured, wrapped block of metric text at its full height.
    private func drawMetricText(_ text: NSAttributedString, y: CGFloat, contentWidth: CGFloat, height: CGFloat) -> CGFloat {
        text.pdfDraw(in: CGRect(x: config.margins.left + 4, y: y, width: contentWidth - 8, height: height))
        return y + height
    }
}

private func wrappedTextAttributes(for style: DeepDiveReportRenderer.TextStyle) -> [NSAttributedString.Key: Any] {
    let paragraphStyle = PDFReadingDirection.paragraphStyle()
    paragraphStyle.lineBreakMode = .byWordWrapping
    paragraphStyle.lineSpacing = 1.5
    switch style {
    case .explanation:
        return [.font: UIFont.systemFont(ofSize: 8.5), .foregroundColor: UIColor.gray, .paragraphStyle: paragraphStyle]
    case .body:
        return [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.darkGray, .paragraphStyle: paragraphStyle]
    }
}

/// A metric's explanation: 8.5 pt grey, word-wrapped, 1 pt line spacing.
private func metricExplanationText(_ explanation: String) -> NSAttributedString {
    let paragraphStyle = PDFReadingDirection.paragraphStyle()
    paragraphStyle.lineBreakMode = .byWordWrapping
    paragraphStyle.lineSpacing = 1.0
    return NSAttributedString(string: explanation, attributes: [
        .font: UIFont.systemFont(ofSize: 8.5),
        .foregroundColor: UIColor.gray,
        .paragraphStyle: paragraphStyle
    ])
}

/// A metric's interpretation line, bulleted and wrapped so a long one (or
/// its translation) keeps its last sentence. One neutral colour: the words
/// carry the reading in every language, and colour guessed from English
/// keywords got it wrong.
private func metricInterpretationText(_ interpretation: String) -> NSAttributedString {
    let paragraphStyle = PDFReadingDirection.paragraphStyle()
    paragraphStyle.lineBreakMode = .byWordWrapping
    return NSAttributedString(string: "\(PDFReadingDirection.bullet) \(interpretation)", attributes: [
        .font: UIFont.systemFont(ofSize: 8.5, weight: .medium),
        .foregroundColor: UIColor.darkGray,
        .paragraphStyle: paragraphStyle
    ])
}

/// Height (rounded up) a wrapped block takes at `width` — measured before
/// drawing so the page-break decision can be made first.
private func wrappedTextHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
    ceil(text.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        context: nil
    ).height)
}
