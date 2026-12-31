import CoreGraphics
import Foundation
import UIKit

// The layout primitives every page draws with: section headings, dividers,
// two-column rows, the footer, and text and durations drawn through `PDFPagePrimitives`. They need the page `Config`, so they are
// not free functions, but they belong to no single page.

extension WorkoutPDFRenderer {
    func drawSectionHeading(_ text: String, at y: inout CGFloat) {
        drawText(text,
                 at: CGPoint(x: report.config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 9, weight: .bold),
                 color: report.config.primary)
        y += 14
    }

    func drawDivider(at y: CGFloat, width: CGFloat, strong: Bool = false) {
        PDFPagePrimitives.drawDivider(
            from: CGPoint(x: report.config.margin, y: y), width: width, strong: strong,
            primary: report.config.primary, divider: report.config.divider
        )
    }

    /// Label on the left, value in a right-hand column of `contentW`. Each
    /// stays in its own column and ends in an ellipsis rather than running
    /// into the other or past the margin.
    func drawTwoColumnRows(_ rows: [(String, String)], startY: inout CGFloat, contentW: CGFloat) {
        let rowH: CGFloat = 14
        let valueWidth = min(260, contentW * 0.45)
        let valueX = report.config.margin + contentW - valueWidth
        for row in rows {
            PDFPagePrimitives.drawTruncated(
                row.0, in: CGRect(x: report.config.margin, y: startY, width: valueX - report.config.margin - 8, height: rowH),
                font: report.config.bodyFont, color: report.config.textSecondary
            )
            PDFPagePrimitives.drawTruncated(
                row.1, in: CGRect(x: valueX, y: startY, width: valueWidth, height: rowH),
                font: report.config.monoFont, color: report.config.textPrimary
            )
            startY += rowH
        }
    }

    /// Page footer: the shared rule, generated/session line and wellness
    /// disclaimer. The disclaimer is on EVERY page: the clinical register of
    /// this report travels well beyond the app, and a reader could print a
    /// single page.
    func drawFooter() {
        let generated = Date().formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LanguageManager.appLocale))
        let config = report.config
        PDFPagePrimitives.drawFooter(
            String(localized: "Generated \(generated) · Session \(report.session.id.uuidString.prefix(8)) · Emuqu", bundle: LanguageManager.appBundle),
            page: PDFPagePrimitives.PageStyle(
                pageSize: config.pageSize, margin: config.margin, captionFont: config.captionFont,
                primary: config.primary, divider: config.divider, textTertiary: config.textTertiary
            )
        )
    }

    func drawText(_ text: String, at origin: CGPoint, font: UIFont, color: UIColor) {
        PDFPagePrimitives.drawText(text, at: origin, font: font, color: color)
    }

    /// Wrapped text at its full measured height (`PDFPagePrimitives`); returns
    /// the y 4 pt below it.
    @discardableResult
    func drawWrappedText(_ text: String, at origin: CGPoint, width: CGFloat, font: UIFont, color: UIColor, lineHeight: CGFloat) -> CGFloat {
        PDFPagePrimitives.drawWrappedText(text, at: origin, width: width, font: font, color: color, lineHeight: lineHeight) + 4
    }

    func formatDuration(_ sec: Int) -> String {
        PDFPagePrimitives.formatDuration(sec)
    }
}
