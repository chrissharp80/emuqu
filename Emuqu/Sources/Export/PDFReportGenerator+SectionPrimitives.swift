// The building blocks the page-1 sections draw with: the section heading,
// the compact metrics grid and the row of compact stat boxes.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
    func drawSectionHeading(_ text: String, yPosition: CGFloat, pageRect: CGRect) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: config.headingFont,
            .foregroundColor: config.primaryColor
        ]

        let rect = CGRect(x: config.margins.left, y: yPosition, width: pageRect.width - config.margins.left - config.margins.right, height: 18)
        text.pdfDraw(in: rect, withAttributes: attributes)

        return yPosition + 20
    }

    func drawCompactMetricsGrid(_ metrics: [(String, String)], yPosition: CGFloat, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let columns = 4
        let colWidth = contentWidth / CGFloat(columns)
        let rowHeight: CGFloat = 28
        var y = yPosition
        for (i, metric) in metrics.enumerated() {
            let col = i % columns
            let row = i / columns
            if col == 0, row > 0 { y += rowHeight }
            drawCompactMetricCell(metric, col: col, row: row, colWidth: colWidth,
                                  rowHeight: rowHeight, contentWidth: contentWidth, y: y)
        }
        let totalRows = (metrics.count + columns - 1) / columns
        return y + CGFloat(totalRows > 0 ? 1 : 0) * rowHeight
    }

    private func drawCompactMetricCell(
        _ metric: (String, String),
        col: Int,
        row: Int,
        colWidth: CGFloat,
        rowHeight: CGFloat,
        contentWidth: CGFloat,
        y: CGFloat
    ) {
        let nameAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        let valueAttr: [NSAttributedString.Key: Any] = [
            .font: config.monoFont,
            .foregroundColor: UIColor.black
        ]
            let x = config.margins.left + CGFloat(col) * colWidth

            // Background for alternating rows
            if row % 2 == 0, col == 0 {
                let rowRect = CGRect(x: config.margins.left, y: y - 2, width: contentWidth, height: rowHeight)
                UIColor(white: 0.97, alpha: 1.0).setFill()
                UIBezierPath(rect: rowRect).fill()
            }

            metric.0.pdfDraw(at: CGPoint(x: x, y: y), withAttributes: nameAttr)
            metric.1.pdfDraw(at: CGPoint(x: x, y: y + 10), withAttributes: valueAttr)
    }

    /// One row of evenly-spaced 36 pt compact stat boxes (the shared
    /// `ReportSectionRenderer.drawStatBoxRow`). Empty titles are spacers.
    func drawStatBoxRow(_ items: [(String, String, UIColor)], y: CGFloat, boxWidth: CGFloat) {
        sections.drawStatBoxRow(items, y: y, boxWidth: boxWidth, boxHeight: 36)
    }
}
