// The tags-and-notes block: the session's tag pills and its free-text notes.

import Foundation
import UIKit

extension OvernightReportRenderer {
    func drawTagsAndNotesSection(
        session: HRVSession,
        yPosition: CGFloat,
        in _: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Tags & Notes", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawSessionTags(session: session, y: y, pageRect: pageRect)
        y = drawSessionNotes(session: session, y: y, pageRect: pageRect)
        return y
    }

    /// Tag pills, wrapped across as many rows as they need.
    private func drawSessionTags(session: HRVSession, y: CGFloat, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        var y = y
        // Tags
        if !session.tags.isEmpty {
            var tagX = config.margins.left
            let tagHeight: CGFloat = 18
            let tagSpacing: CGFloat = 6
            for tag in session.tags {
                (tagX, y) = drawTagPill(tag: tag, x: tagX, y: y, tagHeight: tagHeight, tagSpacing: tagSpacing, contentWidth: contentWidth)
            }
            y += tagHeight + 8
        }
        return y
    }

    /// One pill; wraps to the next row when it would overflow. Returns the pen
    /// position for the next pill.
    private func drawTagPill(tag: ReadingTag, x: CGFloat, y: CGFloat, tagHeight: CGFloat, tagSpacing: CGFloat, contentWidth: CGFloat) -> (CGFloat, CGFloat) {
        var tagX = x
        var y = y
        let tagText = tag.displayName
        let tagAttributes: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.darkGray
        ]
        let tagSize = tagText.size(withAttributes: tagAttributes)
        let tagWidth = tagSize.width + 16
        if tagX + tagWidth > config.margins.left + contentWidth {
            tagX = config.margins.left
            y += tagHeight + 4
        }
        strokeTagPill(tagText, attributes: tagAttributes, x: tagX, y: y, width: tagWidth, height: tagHeight)
        return (tagX + tagWidth + tagSpacing, y)
    }

    /// The whole note, as tall as it wraps to, down to the page's bottom
    /// limit at most (the caller makes room first; see `sessionNotesHeight`).
    private func drawSessionNotes(session: HRVSession, y: CGFloat, pageRect: CGRect) -> CGFloat {
        guard let notes = session.notes, !notes.isEmpty else { return y }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bottomLimit = pageRect.height - config.margins.bottom - 20
        let height = min(sessionNotesHeight(session: session, pageRect: pageRect), max(0, bottomLimit - y))
        sessionNotesAttributed(notes).pdfDraw(in: CGRect(x: config.margins.left, y: y, width: contentWidth, height: height))
        return y + height + 10
    }

    /// Height the session's notes wrap to at the content width; 0 without notes.
    func sessionNotesHeight(session: HRVSession, pageRect: CGRect) -> CGFloat {
        guard let notes = session.notes, !notes.isEmpty else { return 0 }
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        return ceil(sessionNotesAttributed(notes).boundingRect(
            with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height)
    }

    private func sessionNotesAttributed(_ notes: String) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: notes, attributes: [
            .font: config.bodyFont,
            .foregroundColor: UIColor.darkGray,
            .paragraphStyle: paragraphStyle
        ])
    }
}

private func strokeTagPill(_ text: String, attributes: [NSAttributedString.Key: Any], x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
    UIColor(white: 0.9, alpha: 1.0).setFill()
    UIBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: 9).fill()
    text.pdfDraw(at: CGPoint(x: x + 8, y: y + 3), withAttributes: attributes)
}
