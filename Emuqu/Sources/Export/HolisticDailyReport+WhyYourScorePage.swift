// Page 2, "Why your score is what it is": the score synthesis, the
// contribution bars and the helping/hurting lists.

import CoreLocation
import Foundation
import PDFKit
import UIKit

extension HolisticDailyReport {
    func drawWhyYourScorePage(ctx: UIGraphicsPDFRendererContext) {
        PDFReadingDirection.beginPage(ctx)
        var y = config.margin
        let contentW = config.pageSize.width - 2 * config.margin

        drawText(String(localized: "WHY", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                 color: config.textPrimary)
        y += 32
        drawDivider(at: y, width: contentW, strong: true)
        y += 16

        let bundle = LanguageManager.appBundle
        let readiness = combinedReadinessScore()
        y = drawScoreSynthesis(readiness, y: y, contentW: contentW)
        y = drawContributionBars(readiness, y: y, contentW: contentW)
        drawHelpingHurting(y: y, contentW: contentW, bundle: bundle)
    }

    /// The one-line "why" — combined readiness plus what drove it.
    func drawScoreSynthesis(
        _ readiness: (value: Double, tier: String, contributions: [ScoreContribution]), y: CGFloat, contentW: CGFloat
    ) -> CGFloat {
        let scoreColor = readinessBandColour(readiness.value)
        let scoreRect = CGRect(x: config.margin, y: y, width: contentW, height: 60)
        scoreColor.withAlphaComponent(0.10).setFill()
        UIBezierPath(roundedRect: scoreRect, cornerRadius: 8).fill()
        drawScoreSynthesisLabels(readiness: readiness, scoreColor: scoreColor, in: scoreRect)
        return y + scoreRect.height + 22
    }

    func drawScoreSynthesisLabels(
        readiness: (value: Double, tier: String, contributions: [ScoreContribution]),
        scoreColor: UIColor,
        in scoreRect: CGRect
    ) {
        drawText(String(format: "%.1f / 10", locale: LanguageManager.appLocale, readiness.value),
                 at: CGPoint(x: scoreRect.minX + 16, y: scoreRect.minY + 12),
                 font: UIFont.systemFont(ofSize: 22, weight: .heavy),
                 color: scoreColor)
        drawText(String(localized: "Combined Readiness", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: scoreRect.minX + 16, y: scoreRect.minY + 38),
                 font: UIFont.systemFont(ofSize: 9, weight: .regular),
                 color: config.textTertiary)
        drawText(readiness.tier,
                 at: CGPoint(x: scoreRect.minX + 200, y: scoreRect.minY + 22),
                 font: UIFont.systemFont(ofSize: 12, weight: .semibold),
                 color: config.textPrimary)
    }

    func drawContributionBars(
        _ readiness: (value: Double, tier: String, contributions: [ScoreContribution]), y: CGFloat, contentW: CGFloat
    ) -> CGFloat {
        var y = y
        let scoreColor = readinessBandColour(readiness.value)
        // Contributions bars
        drawText(String(localized: "CONTRIBUTIONS", bundle: LanguageManager.appBundle),
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: config.primary)
        y += 22
        for c in readiness.contributions {
            y = drawContributionBar(contribution: c, scoreColor: scoreColor, y: y, contentW: contentW)
        }
        return y
    }

    /// One labelled bar: name on the left, filled track, value on the right.
    func drawContributionBar(contribution c: ScoreContribution, scoreColor: UIColor, y: CGFloat, contentW: CGFloat) -> CGFloat {
        var y = y
        // Label and weight
        drawText(c.name,
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 11, weight: .regular),
                 color: config.textPrimary)
        let valueLabel = String(format: "%.1f × %d%%", locale: LanguageManager.appLocale, c.score, Int((c.weight * 100).rounded()))
        let valueAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: config.textSecondary
        ]
        let valueSize = (valueLabel as NSString).size(withAttributes: valueAttr)
        drawText(valueLabel,
                 at: CGPoint(x: config.margin + contentW - valueSize.width, y: y + 1),
                 font: UIFont.monospacedSystemFont(ofSize: 10, weight: .regular),
                 color: config.textSecondary)
        y += 16
        drawContributionTrack(contribution: c, scoreColor: scoreColor, y: y, contentW: contentW)
        y += 12
        return drawContributionSubline(contribution: c, y: y, contentW: contentW)
    }

    /// The filled track itself.
    func drawContributionTrack(contribution c: ScoreContribution, scoreColor: UIColor, y: CGFloat, contentW: CGFloat) {
        // Bar
        let barH: CGFloat = 6
        let barRect = CGRect(x: config.margin, y: y, width: contentW, height: barH)
        config.divider.setFill()
        UIBezierPath(roundedRect: barRect, cornerRadius: barH / 2).fill()
        let fillW = max(0, min(1, c.score / 10)) * contentW
        let fillRect = CGRect(x: config.margin, y: y, width: fillW, height: barH)
        scoreColor.setFill()
        UIBezierPath(roundedRect: fillRect, cornerRadius: barH / 2).fill()
    }

    func drawContributionSubline(contribution c: ScoreContribution, y: CGFloat, contentW: CGFloat) -> CGFloat {
        var y = y
        // Sub-line interpretation
        drawText(c.note,
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 9, weight: .regular),
                 color: config.textTertiary)
        y += 18
        return y
    }

    func drawHelpingHurting(y: CGFloat, contentW: CGFloat, bundle: Bundle) {
        // One parameterised section rather than two near-identical blocks
        // differing only in heading, bullet colour and cap (4 vs 3), so the
        // two cannot drift apart by hand.
        let helping = whatsHelpingPoints()
        var y = drawHelpingHurtingSection(
            title: String(localized: "WHAT'S HELPING", bundle: bundle),
            points: helping, limit: 4, bulletColour: config.sage,
            y: y, contentW: contentW
        )
        if !helping.isEmpty { y += 10 }
        _ = drawHelpingHurtingSection(
            title: String(localized: "WHAT'S HURTING", bundle: bundle),
            points: whatsHurtingPoints(), limit: 3, bulletColour: config.primary,
            y: y, contentW: contentW
        )
        drawFooter(pageNumber: 2)
    }

    /// A titled run of dotted bullets; returns the y it was given when the
    /// section has nothing to say, so an empty one prints no heading.
    func drawHelpingHurtingSection(
        title: String,
        points: [String],
        limit: Int,
        bulletColour: UIColor,
        y: CGFloat,
        contentW: CGFloat
    ) -> CGFloat {
        guard !points.isEmpty else { return y }
        drawText(title,
                 at: CGPoint(x: config.margin, y: y),
                 font: UIFont.systemFont(ofSize: 11, weight: .bold),
                 color: config.primary)
        var y = y + 18
        for point in points.prefix(limit) {
            bulletColour.setFill()
            UIBezierPath(ovalIn: CGRect(x: config.margin + 2, y: y + 6, width: 5, height: 5)).fill()
            y = drawWrappedText(point,
                                at: CGPoint(x: config.margin + 16, y: y),
                                width: contentW - 16,
                                font: UIFont.systemFont(ofSize: 11, weight: .regular),
                                color: config.textPrimary,
                                lineHeight: 14) + 4
        }
        return y
    }
}
