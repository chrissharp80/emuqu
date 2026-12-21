// The summary card: the hero RMSSD with its rating and age context, the readiness
// gauge, the HR stat boxes, and the colours they share.

import Foundation
import UIKit

extension ReportSectionRenderer {
    /// `rating` is how the hero rates tonight's RMSSD (`heroHRVRating`).
    func drawSummaryCard(result: HRVAnalysisResult, ans: ANSMetrics?, compositeScore: Double? = nil, rating: HeroHRVRating, yPosition: CGFloat, in context: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        var y = drawSummaryHero(result: result, rating: rating, ans: ans, compositeScore: compositeScore, y: yPosition, contentWidth: contentWidth, in: context)
        y = drawSummaryHRStats(result: result, y: y, contentWidth: contentWidth)
        return y
    }

    /// The big RMSSD number, its assessment badge and age context, with the
    /// readiness gauge on the right.
    private func drawSummaryHero(result: HRVAnalysisResult, rating: HeroHRVRating, ans: ANSMetrics?, compositeScore: Double?, y: CGFloat, contentWidth: CGFloat, in context: UIGraphicsPDFRendererContext) -> CGFloat {
        var y = y
        // Large HRV Hero Section
        let heroHeight: CGFloat = 90
        let heroRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: heroHeight)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: heroRect, cornerRadius: 10).fill()
        drawHeroRMSSDValue(result: result, color: heroColor(rating), y: y)
        drawHeroAssessment(rating, y: y)
        // Readiness gauge on the right side — prefer composite score (includes sleep/training/vitals)
        if let gauge = HeroGauge(compositeScore: compositeScore, readiness: ans?.readinessScore) {
            drawHeroGauge(gauge, centerX: heroRect.maxX - 70, centerY: y + 45, radius: 35, in: context)
        }

        y += heroHeight + 10
        return y
    }

    /// The big RMSSD number with "ms" after it. The pair keeps its
    /// left-to-right order on a mirrored page, as "45 ms" does inside a line.
    private func drawHeroRMSSDValue(result: HRVAnalysisResult, color: UIColor, y: CGFloat) {
        let rmssd = result.timeDomain.rmssd
        let rmssdValueAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 48, weight: .bold),
            .foregroundColor: color
        ]
        let unitAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: UIColor.gray
        ]
        let rmssdValue = String(format: "%.0f", locale: LanguageManager.appLocale, rmssd)
        let rmssdSize = rmssdValue.size(withAttributes: rmssdValueAttr)
        let unitX = config.margins.left + 25 + rmssdSize.width
        let pairWidth = unitX + "ms".size(withAttributes: unitAttr).width - (config.margins.left + 20)
        PDFReadingDirection.drawingLeftToRight(minX: config.margins.left + 20, width: pairWidth) {
            rmssdValue.pdfDraw(at: CGPoint(x: config.margins.left + 20, y: y + 15), withAttributes: rmssdValueAttr)
            "ms".pdfDraw(at: CGPoint(x: unitX, y: y + 40), withAttributes: unitAttr)
        }
    }

    /// "HRV (RMSSD)" caption plus the assessment badge and, for the
    /// population band, the age-context phrase just after the badge.
    private func drawHeroAssessment(_ rating: HeroHRVRating, y: CGFloat) {
        // HRV label and assessment
        let hrvLabelAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        String(localized: "HRV (RMSSD)", bundle: LanguageManager.appBundle).pdfDraw(at: CGPoint(x: config.margins.left + 20, y: y + 68), withAttributes: hrvLabelAttr)
        let badgeMaxX = drawHeroBadge(rating, y: y)
        if let ageContext = rating.ageContext {
            drawHeroAgeContext(ageContext, x: badgeMaxX + 8, y: y)
        }
    }

    /// Where the assessment badge starts: 85 pt in, or after the "HRV (RMSSD)"
    /// caption when a translation of it runs longer than that.
    private var heroBadgeX: CGFloat {
        let label = String(localized: "HRV (RMSSD)", bundle: LanguageManager.appBundle)
        let labelWidth = label.size(withAttributes: [.font: config.captionFont]).width
        return config.margins.left + max(85, 20 + ceil(labelWidth) + 8)
    }

    /// The assessment badge; returns its right edge so the age phrase can
    /// follow the badge as drawn.
    private func drawHeroBadge(_ rating: HeroHRVRating, y: CGFloat) -> CGFloat {
        let rmssdColor = heroColor(rating)
        // Assessment badge; a reading the score replaced is named as not used.
        let assessment = rating.replacedByBaseline ? ScoreBreakdownCopy.setAsideLabel : rating.category.localizedLabel
        let badgeAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: rmssdColor
        ]
        let badgeSize = assessment.size(withAttributes: badgeAttr)
        let badgeRect = CGRect(x: heroBadgeX, y: y + 66, width: badgeSize.width + 12, height: 16)
        rmssdColor.withAlphaComponent(0.15).setFill()
        UIBezierPath(roundedRect: badgeRect, cornerRadius: 8).fill()
        assessment.pdfDraw(at: CGPoint(x: badgeRect.minX + 6, y: y + 68), withAttributes: badgeAttr)
        return badgeRect.maxX
    }

    /// Age context (e.g. "Above average for your age") at `x`.
    private func drawHeroAgeContext(_ ageContext: String, x: CGFloat, y: CGFloat) {
        let contextAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8, weight: .regular),
            .foregroundColor: UIColor.gray
        ]
        ageContext.pdfDraw(at: CGPoint(x: x, y: y + 68), withAttributes: contextAttr)
    }

    private func drawSummaryHRStats(result: HRVAnalysisResult, y: CGFloat, contentWidth: CGFloat) -> CGFloat {
        let y = y
        // HR Stats Row
        let statsHeight: CGFloat = 50
        let statsRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: statsHeight)
        UIColor(white: 0.98, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: statsRect, cornerRadius: 8).fill()

        let boxWidth = contentWidth / 4
        let hrStats: [(String, String, UIColor)] = [
            (String(localized: "Min HR", bundle: LanguageManager.appBundle), result.markingEstimate(String(format: "%.0f bpm", locale: LanguageManager.appLocale, result.recordingMinHR), for: .hrRange), config.secondaryColor),
            (String(localized: "Avg HR", bundle: LanguageManager.appBundle), String(format: "%.0f bpm", locale: LanguageManager.appLocale, result.recordingMeanHR), config.accentColor),
            (String(localized: "Max HR", bundle: LanguageManager.appBundle), result.markingEstimate(String(format: "%.0f bpm", locale: LanguageManager.appLocale, result.recordingMaxHR), for: .hrRange), UIColor(red: 0.8, green: 0.4, blue: 0.5, alpha: 1)),
            ("SDNN", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, result.timeDomain.sdnn), for: .sdnn), config.primaryColor)
        ]
        drawStatBoxRow(hrStats, y: y + 6, boxWidth: boxWidth, boxHeight: statsHeight - 12)
        return y + statsHeight + 15
    }

    /// One row of evenly-spaced compact stat boxes from the left margin, each
    /// inset 4 pt; an empty title leaves its column blank. The one copy of
    /// this loop: the generator's sleep, training and vitals rows use it too.
    func drawStatBoxRow(_ items: [(String, String, UIColor)], y: CGFloat, boxWidth: CGFloat, boxHeight: CGFloat) {
        for (i, stat) in items.enumerated() where !stat.0.isEmpty {
            let boxX = config.margins.left + CGFloat(i) * boxWidth
            drawCompactStatBox(
                title: stat.0,
                value: stat.1,
                color: stat.2,
                rect: CGRect(x: boxX + 4, y: y, width: boxWidth - 8, height: boxHeight)
            )
        }
    }

    func drawHeroGauge(_ gauge: HeroGauge, centerX: CGFloat, centerY: CGFloat, radius: CGFloat, in context: UIGraphicsPDFRendererContext) {
        drawGaugeArcs(gauge, centerX: centerX, centerY: centerY, radius: radius, in: context)
        drawGaugeScoreText(gauge, centerX: centerX, centerY: centerY)
        drawGaugeLabel(gauge.label, centerX: centerX, centerY: centerY, radius: radius)
    }

    /// Grey track plus the coloured sweep proportional to the score.
    private func drawGaugeArcs(_ gauge: HeroGauge, centerX: CGFloat, centerY: CGFloat, radius: CGFloat, in context: UIGraphicsPDFRendererContext) {
        let ctx = context.cgContext
        ctx.saveGState()
        strokeGaugeTrack(centerX: centerX, centerY: centerY, radius: radius)
        strokeGaugeSweep(gauge, centerX: centerX, centerY: centerY, radius: radius)
        ctx.restoreGState()
    }

    private func strokeGaugeSweep(_ gauge: HeroGauge, centerX: CGFloat, centerY: CGFloat, radius: CGFloat) {
        gaugeColor(gauge).setStroke()
        let score = gauge.score
        let scoreAngle = .pi * 0.75 + (.pi * 1.5 * CGFloat(score / 10.0))
        let scorePath = UIBezierPath(
            arcCenter: CGPoint(x: centerX, y: centerY),
            radius: radius,
            startAngle: .pi * 0.75,
            endAngle: scoreAngle,
            clockwise: true
        )
        scorePath.lineWidth = 8
        scorePath.lineCapStyle = .round
        scorePath.stroke()
    }

    private func drawGaugeScoreText(_ gauge: HeroGauge, centerX: CGFloat, centerY: CGFloat) {
        let (score, scoreColor) = (gauge.score, gaugeColor(gauge))
        // Score text in center
        let scoreText = String(format: "%.1f", locale: LanguageManager.appLocale, score)
        let scoreAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 18, weight: .bold),
            .foregroundColor: scoreColor
        ]
        let scoreSize = scoreText.size(withAttributes: scoreAttr)
        scoreText.pdfDraw(at: CGPoint(x: centerX - scoreSize.width / 2, y: centerY - 10), withAttributes: scoreAttr)

        // "/10" below
        let subAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        "/10".pdfDraw(at: CGPoint(x: centerX - 8, y: centerY + 8), withAttributes: subAttr)
    }

    func drawCompactStatBox(title: String, value: String, color: UIColor, rect: CGRect) {
        // Title
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 7, weight: .medium),
            .foregroundColor: UIColor.gray
        ]
        title.pdfDraw(at: CGPoint(x: rect.minX + 4, y: rect.minY), withAttributes: titleAttr)

        // Value
        let valueAttr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .bold),
            .foregroundColor: color
        ]
        value.pdfDraw(at: CGPoint(x: rect.minX + 4, y: rect.minY + 12), withAttributes: valueAttr)
    }

    /// Get age-adjusted HRV interpretation using user settings
    func ageAdjustedInterpretation(_ rmssd: Double) -> RMSSDInterpretation {
        let settings = settingsProvider()
        let sex: AgeAdjustedHRV.Sex? = switch settings.biologicalSex {
        case .male: .male
        case .female: .female
        case .other, .none: nil
        }
        return AgeAdjustedHRV.interpret(rmssd: rmssd, age: settings.age, sex: sex)
    }

    /// How the hero rates tonight's RMSSD, and the age phrase that goes with it.
    struct HeroHRVRating {
        let category: RMSSDCategory
        /// Only for the population band; a personal rating has no age phrase.
        let ageContext: String?
        /// A reading the score replaced with the baseline: no tier is drawn.
        var replacedByBaseline = false
    }

    /// The tier's colour, or gray for a reading the score replaced.
    func heroColor(_ rating: HeroHRVRating) -> UIColor {
        rating.replacedByBaseline ? UIColor.gray : hrvCategoryColor(rating.category)
    }

    /// Against the score's baseline once there is one — the score's own
    /// bands, as the report's summary and Today word it
    /// (`AnalysisSummaryGenerator.personalCategory(rmssd:stats:)`) — and by
    /// age and sex before that. `replacedByBaseline` is set for a reading the
    /// score replaced with the baseline, which is then not graded.
    func heroHRVRating(_ rmssd: Double, baselineStats: BaselineTracker.RecoveryBaselineStats?, replacedByBaseline: Bool) -> HeroHRVRating {
        if let category = AnalysisSummaryGenerator.personalCategory(rmssd: rmssd, stats: baselineStats) {
            return HeroHRVRating(category: category, ageContext: nil, replacedByBaseline: replacedByBaseline)
        }
        let interpretation = ageAdjustedInterpretation(rmssd)
        return HeroHRVRating(category: interpretation.category, ageContext: interpretation.localizedAgeContext)
    }

    func hrvCategoryColor(_ category: RMSSDCategory) -> UIColor {
        switch category {
        case .excellent: config.secondaryColor
        case .good: config.secondaryColor.withAlphaComponent(0.8)
        case .fair: UIColor(red: 0.85, green: 0.65, blue: 0.2, alpha: 1)
        case .reduced: UIColor.orange
        case .low: config.accentColor
        }
    }

    /// A recovery score is coloured by its verdict, as in the app.
    private func gaugeColor(_ gauge: HeroGauge) -> UIColor {
        switch gauge {
        case let .recovery(score): UIColor(ScoreVerdict(score: score * 10).color)
        case let .readiness(score): readinessColor(score)
        }
    }

    /// Readiness color on the readiness-label tiers
    /// (`RecoveryScoreConstants.ReadinessLabels`: Ready / Moderate / Fatigued / Rest).
    func readinessColor(_ score: Double) -> UIColor {
        let tiers = RecoveryScoreConstants.ReadinessLabels.self
        if score >= tiers.readyThreshold { return config.secondaryColor }
        if score >= tiers.moderateThreshold { return UIColor(red: 0.85, green: 0.65, blue: 0.2, alpha: 1) }
        if score >= tiers.fatiguedThreshold { return config.accentColor }
        return UIColor(red: 0.76, green: 0.42, blue: 0.42, alpha: 1)
    }
}

private func strokeGaugeTrack(centerX: CGFloat, centerY: CGFloat, radius: CGFloat) {
    UIColor(white: 0.9, alpha: 1.0).setStroke()
    let bgPath = UIBezierPath(
        arcCenter: CGPoint(x: centerX, y: centerY),
        radius: radius,
        startAngle: .pi * 0.75,
        endAngle: .pi * 2.25,
        clockwise: true
    )
    bgPath.lineWidth = 8
    bgPath.lineCapStyle = .round
    bgPath.stroke()
}

private func drawGaugeLabel(_ label: String, centerX: CGFloat, centerY: CGFloat, radius: CGFloat) {
    let labelAttr: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 7, weight: .medium),
        .foregroundColor: UIColor.gray
    ]
    label.pdfDraw(at: CGPoint(x: centerX - 16, y: centerY + radius + 2), withAttributes: labelAttr)
}
