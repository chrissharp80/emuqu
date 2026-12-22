// The recovery-score breakdown: the composite badge and verdict, one bar per factor,
// and the vitals penalties with their explanation.

import Foundation
import UIKit

extension ReportSectionRenderer {
    /// Height of the composite-score badge. Named because the badge is drawn in
    /// one function and the cursor is advanced past it in the next.
    private static let compositeBadgeHeight: CGFloat = 28

    /// Height of one factor row; the loop advances by it and the row draws to it.
    private static let factorRowHeight: CGFloat = 38

    /// Colour for a factor's impact — green helping, red hurting, yellow neutral.
    /// One definition; the dot and the bar fill both read from it.
    private func factorImpactColour(_ impact: RecoveryScoreCalculator.ScoreFactor.Impact) -> UIColor {
        switch impact {
        case .positive: config.secondaryColor
        case .neutral: UIColor.systemYellow
        case .negative: config.accentColor
        }
    }

    /// Draw the recovery score breakdown showing each factor's contribution and vitals penalties.
    /// `advice` is the advice gate's read of the report's training load, so the
    /// message under the badge words the same advice as the report's steps.
    func drawScoreBreakdownSection(
        breakdown: RecoveryScoreCalculator.ScoreBreakdown, advice: TrainingAdviceGate.Assessment?,
        yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        var y = yPosition

        y = drawSectionHeading(String(localized: "Recovery Score Breakdown", bundle: LanguageManager.appBundle), yPosition: y, pageRect: pageRect)
        y = drawCompositeScoreBadge(breakdown: breakdown, y: y, contentWidth: contentWidth)
        y = drawCompositeMessage(breakdown: breakdown, advice: advice, y: y, contentWidth: contentWidth)
        y = drawFactorBars(breakdown: breakdown, y: y, contentWidth: contentWidth)
        y = drawVitalsPenalties(breakdown: breakdown, y: y, contentWidth: contentWidth)
        return drawWeightedAverageNote(breakdown: breakdown, y: y, contentWidth: contentWidth)
    }

    private func drawCompositeScoreBadge(breakdown: RecoveryScoreCalculator.ScoreBreakdown, y: CGFloat, contentWidth: CGFloat) -> CGFloat {
        let badgeColor = diagnosticColorForScore(breakdown.compositeScore)
        let badgeRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: Self.compositeBadgeHeight)
        badgeColor.withAlphaComponent(0.1).setFill()
        UIBezierPath(roundedRect: badgeRect, cornerRadius: 6).fill()
        drawCompositeScoreBadgeLabels(breakdown: breakdown, badgeColor: badgeColor, y: y)
        return y
    }

    private func drawCompositeScoreBadgeLabels(
        breakdown: RecoveryScoreCalculator.ScoreBreakdown,
        badgeColor: UIColor,
        y: CGFloat
    ) {
        let scoreStr = ScoreVerdict.shownValue(breakdown.compositeScore)
            .map { String(format: "%.0f", locale: LanguageManager.appLocale, $0) } ?? "--"
        let tierStr = String(localized: "Tier \(breakdown.tier)", bundle: LanguageManager.appBundle)
        let scoreBadgeAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 16, weight: .bold),
            .foregroundColor: badgeColor
        ]
        scoreStr.pdfDraw(at: CGPoint(x: config.margins.left + 12, y: y + 5), withAttributes: scoreBadgeAttr)

        let tierAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        tierStr.pdfDraw(at: CGPoint(x: config.margins.left + 50, y: y + 10), withAttributes: tierAttr)
    }

    /// The verdict line, wrapped across the full width under the badge: a
    /// long message (the baseline-drift note runs to ~170 characters) drawn
    /// on one right-aligned line ran over the score and off the page.
    private func drawCompositeMessage(
        breakdown: RecoveryScoreCalculator.ScoreBreakdown, advice: TrainingAdviceGate.Assessment?,
        y: CGFloat, contentWidth: CGFloat
    ) -> CGFloat {
        let layout = compositeMessageLayout(breakdown: breakdown, advice: advice, contentWidth: contentWidth)
        let top = y + Self.compositeBadgeHeight + 4
        layout.message.pdfDraw(in: CGRect(x: config.margins.left + 8, y: top, width: contentWidth - 16, height: layout.height), withAttributes: layout.attributes)
        return top + layout.height + 8
    }

    /// The verdict message, its style and its wrapped height at the width
    /// drawCompositeMessage draws it.
    private func compositeMessageLayout(
        breakdown: RecoveryScoreCalculator.ScoreBreakdown, advice: TrainingAdviceGate.Assessment?, contentWidth: CGFloat
    ) -> (message: String, attributes: [NSAttributedString.Key: Any], height: CGFloat) {
        let msgAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9),
            .foregroundColor: UIColor.darkGray
        ]
        let message = ScoreBreakdownCopy.message(for: breakdown, advice: advice)
        let bounds = message.boundingRect(
            with: CGSize(width: contentWidth - 16, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: msgAttr, context: nil
        )
        return (message, msgAttr, ceil(bounds.height))
    }

    /// The height drawScoreBreakdownSection takes for this breakdown, so the
    /// caller can start a new page before it instead of drawing the factor
    /// rows over the footer. Mirrors each block's advance: heading 20, badge
    /// and message, one row per factor, the penalty block, the math line, 8.
    func scoreBreakdownHeight(
        breakdown: RecoveryScoreCalculator.ScoreBreakdown, advice: TrainingAdviceGate.Assessment?, contentWidth: CGFloat
    ) -> CGFloat {
        let message = compositeMessageLayout(breakdown: breakdown, advice: advice, contentWidth: contentWidth).height
        let factors = CGFloat(breakdown.factors.count) * (Self.factorRowHeight + 4)
        let penalties: CGFloat = breakdown.penalties.isEmpty ? 0 : 18 + CGFloat(breakdown.penalties.count) * 12 + 28
        let mathLine: CGFloat = showsWeightedAverageNote(breakdown) ? 14 : 0
        return 20 + Self.compositeBadgeHeight + 4 + message + 8 + factors + penalties + mathLine + 8
    }

    /// One horizontal bar per scoring factor, in the order the score uses them.
    private func drawFactorBars(breakdown: RecoveryScoreCalculator.ScoreBreakdown, y: CGFloat, contentWidth: CGFloat) -> CGFloat {
        var y = y
        for factor in breakdown.factors {
            drawFactorRow(factor: factor, y: y, contentWidth: contentWidth)
            y += Self.factorRowHeight + 4
        }
        return y
    }

    /// Colour dot and label — the left half of the line above the bar.
    private func drawFactorRow(factor: RecoveryScoreCalculator.ScoreFactor, y: CGFloat, contentWidth: CGFloat) {
        let barHeight = Self.factorRowHeight
        let factorRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: barHeight)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: factorRect, cornerRadius: 4).fill()

        // Color dot
        factorImpactColour(factor.impact).setFill()
        UIBezierPath(ovalIn: CGRect(x: config.margins.left + 8, y: y + 6, width: 6, height: 6)).fill()

        // Label
        let labelAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: UIColor.black
        ]
        // The stored label ("HRV", "Sleep", "Vitals") is an English catalogue
        // key, shown in the app's language as the Holistic report does.
        let label = LanguageManager.appBundle.localizedString(forKey: factor.label, value: factor.label, table: nil)
        label.pdfDraw(at: CGPoint(x: config.margins.left + 20, y: y + 3), withAttributes: labelAttr)
        drawFactorScoreAndWeight(factor: factor, y: y, contentWidth: contentWidth)
        drawFactorProgressBar(factor: factor, y: y, contentWidth: contentWidth)
    }

    /// The right-aligned "72 × 30%" pair, kept in that order on a mirrored
    /// page.
    private func drawFactorScoreAndWeight(factor: RecoveryScoreCalculator.ScoreFactor, y: CGFloat, contentWidth: CGFloat) {
        // Score + weight
        let scoreValAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: factorImpactColour(factor.impact)
        ]
        let weightAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        let scoreText = String(format: "%.0f", locale: LanguageManager.appLocale, factor.score)
        let weightText = String(format: " × %.0f%%", locale: LanguageManager.appLocale, factor.weight * 100)
        let scoreSize = scoreText.size(withAttributes: scoreValAttr)
        let weightSize = weightText.size(withAttributes: weightAttr)
        let rightX = config.margins.left + contentWidth - scoreSize.width - weightSize.width - 12
        PDFReadingDirection.drawingLeftToRight(minX: rightX, width: scoreSize.width + weightSize.width) {
            scoreText.pdfDraw(at: CGPoint(x: rightX, y: y + 3), withAttributes: scoreValAttr)
            weightText.pdfDraw(at: CGPoint(x: rightX + scoreSize.width, y: y + 5), withAttributes: weightAttr)
        }
    }

    /// The progress track and its fill.
    private func drawFactorProgressBar(factor: RecoveryScoreCalculator.ScoreFactor, y: CGFloat, contentWidth: CGFloat) {
        // Progress bar
        let barTrackRect = CGRect(x: config.margins.left + 20, y: y + 20, width: contentWidth - 40, height: 4)
        UIColor(white: 0.88, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: barTrackRect, cornerRadius: 2).fill()

        let fillWidth = barTrackRect.width * CGFloat(min(factor.score, 100) / 100.0)
        let barFillRect = CGRect(x: barTrackRect.minX, y: barTrackRect.minY, width: fillWidth, height: barTrackRect.height)
        factorImpactColour(factor.impact).setFill()
        UIBezierPath(roundedRect: barFillRect, cornerRadius: 2).fill()
        drawFactorDetail(factor: factor, y: y, contentWidth: contentWidth)
    }

    /// Bounded and clipped to the factor row so a long vitals string
    /// cannot overrun into the page footer.
    private func drawFactorDetail(factor: RecoveryScoreCalculator.ScoreFactor, y: CGFloat, contentWidth: CGFloat) {
        let detailParagraph = NSMutableParagraphStyle()
        detailParagraph.lineBreakMode = .byTruncatingTail
        let detailAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 7.5),
            .foregroundColor: UIColor.gray,
            .paragraphStyle: detailParagraph
        ]
        let detailRect = CGRect(x: config.margins.left + 20, y: y + 27, width: contentWidth - 40, height: 10)
        let detail = factor.displayDetail(temperatureUnit: settingsProvider().temperatureUnit)
        detail.pdfDraw(in: detailRect, withAttributes: detailAttr)
    }

    private func drawVitalsPenalties(breakdown: RecoveryScoreCalculator.ScoreBreakdown, y: CGFloat, contentWidth: CGFloat) -> CGFloat {
        guard !breakdown.penalties.isEmpty else { return y }
        var y = y + 4
        String(localized: "Vitals Penalties Applied:", bundle: LanguageManager.appBundle).pdfDraw(
            at: CGPoint(x: config.margins.left + 8, y: y),
            withAttributes: [
                .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: config.accentColor
            ]
        )
        y += 14
        for penalty in breakdown.displayPenalties {
            "  ⚠ \(penalty)".pdfDraw(at: CGPoint(x: config.margins.left + 8, y: y), withAttributes: [
                .font: UIFont.systemFont(ofSize: 8.5),
                .foregroundColor: UIColor(red: 0.6, green: 0.3, blue: 0.3, alpha: 1)
            ])
            y += 12
        }
        drawPenaltyExplanation(y: y + 2, contentWidth: contentWidth)
        return y + 28
    }

    /// Why penalties exist at all — they are deducted after the weighted
    /// composite, so the factor rows above will not add up to the badge.
    private func drawPenaltyExplanation(y: CGFloat, contentWidth: CGFloat) {
        let penaltyExplain = String(localized: "Vitals penalties are deducted after the weighted composite. Elevated respiratory rate, temperature, or low SpO₂ signal physiological stress that may not yet appear in HRV.", bundle: LanguageManager.appBundle)
        let explainRect = CGRect(x: config.margins.left + 8, y: y, width: contentWidth - 16, height: 24)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping
        NSAttributedString(string: penaltyExplain, attributes: [
            .font: UIFont.systemFont(ofSize: 7.5),
            .foregroundColor: UIColor.gray,
            .paragraphStyle: paragraphStyle
        ]).pdfDraw(in: explainRect)
    }

    /// The math line appears when penalties applied and the composite sits
    /// more than a point under the weighted average — the condition the
    /// app's penalty message (`ScoreBreakdownCopy`) uses.
    private func showsWeightedAverageNote(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown) -> Bool {
        breakdown.compositeScore.isFinite && !breakdown.penalties.isEmpty && breakdown.gapFromFactors > 1
    }

    /// Transparency line: when vitals penalties took more than a point off the
    /// weighted average, say so rather than letting the bars look wrong. A gap
    /// with no penalty behind it (baseline drift) is not labelled "Vitals".
    private func drawWeightedAverageNote(breakdown: RecoveryScoreCalculator.ScoreBreakdown, y: CGFloat, contentWidth: CGFloat) -> CGFloat {
        var y = y
        // Weighted average vs final (transparency)
        if showsWeightedAverageNote(breakdown) {
            let mathAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 8, weight: .regular),
                .foregroundColor: UIColor.darkGray
            ]
            let penaltyTotal = breakdown.gapFromFactors
            let weightedAvg = breakdown.compositeScore + penaltyTotal
            let mathStr = String(localized: "Weighted average: \(String(format: "%.1f", locale: LanguageManager.appLocale, weightedAvg))  −  Vitals: \(String(format: "%.1f", locale: LanguageManager.appLocale, penaltyTotal))  =  Final: \(String(format: "%.0f", locale: LanguageManager.appLocale, breakdown.compositeScore))", bundle: LanguageManager.appBundle)
            mathStr.pdfDraw(at: CGPoint(x: config.margins.left + 8, y: y), withAttributes: mathAttr)
            y += 14
        }

        return y + 8
    }
}
