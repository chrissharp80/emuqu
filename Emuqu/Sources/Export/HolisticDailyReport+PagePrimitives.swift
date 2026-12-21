// The drawing primitives both pages use (text, wrapped text, dividers, the
// footer, durations), drawn through the shared PDFPagePrimitives.

import CoreLocation
import Foundation
import PDFKit
import UIKit

extension HolisticDailyReport {
    func drawText(_ text: String, at origin: CGPoint, font: UIFont, color: UIColor) {
        PDFPagePrimitives.drawText(text, at: origin, font: font, color: color)
    }

    @discardableResult
    func drawWrappedText(_ text: String, at origin: CGPoint, width: CGFloat, font: UIFont, color: UIColor, lineHeight: CGFloat) -> CGFloat {
        PDFPagePrimitives.drawWrappedText(text, at: origin, width: width, font: font, color: color, lineHeight: lineHeight)
    }

    /// The height `drawWrappedText` will use for `text`, so a box can be sized
    /// to its contents before it is drawn.
    func wrappedTextHeight(_ text: String, width: CGFloat, font: UIFont, lineHeight: CGFloat) -> CGFloat {
        PDFPagePrimitives.wrappedTextHeight(text, width: width, font: font, lineHeight: lineHeight)
    }

    /// A rule `width` long from `x` (the left margin by default).
    func drawDivider(at y: CGFloat, x: CGFloat? = nil, width: CGFloat, strong: Bool) {
        PDFPagePrimitives.drawDivider(
            from: CGPoint(x: x ?? config.margin, y: y), width: width, strong: strong,
            primary: config.primary, divider: config.divider
        )
    }

    /// Page footer: the shared rule, page line and wellness disclaimer. The
    /// generation time is local and in the app's language, as the other
    /// reports print it.
    func drawFooter(pageNumber: Int) {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = LanguageManager.appLocale
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short
        PDFPagePrimitives.drawFooter(
            String(localized: "Emuqu · Daily Report · Page \(pageNumber) · \(dateFormatter.string(from: Date()))", bundle: LanguageManager.appBundle),
            page: PDFPagePrimitives.PageStyle(
                pageSize: config.pageSize, margin: config.margin, captionFont: config.captionFont,
                primary: config.primary, divider: config.divider, textTertiary: config.textTertiary
            )
        )
    }

    func formatDuration(_ sec: Int) -> String {
        PDFPagePrimitives.formatDuration(sec)
    }
}
