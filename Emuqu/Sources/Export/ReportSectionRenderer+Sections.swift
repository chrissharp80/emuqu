import Foundation
import UIKit

// Header, summary, metric sections, auto-pagination and the score breakdown.

extension ReportSectionRenderer {
    // MARK: - Header & Summary

    func drawHeader(session: HRVSession, result _: HRVAnalysisResult, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        var yPosition = config.margins.top
        yPosition = drawHeaderBrand(yPosition: yPosition, contentWidth: contentWidth)
        yPosition = drawHeaderSessionInfo(session: session, yPosition: yPosition, contentWidth: contentWidth)
        return drawHeaderDemographics(yPosition: yPosition, contentWidth: contentWidth)
    }

    private func drawHeaderBrand(yPosition: CGFloat, contentWidth: CGFloat) -> CGFloat {
        // App brand with accent bar
        let accentRect = CGRect(x: config.margins.left, y: yPosition, width: 4, height: 44)
        config.primaryColor.setFill()
        UIBezierPath(roundedRect: accentRect, cornerRadius: 2).fill()

        let brandName = "Emuqu"
        let brandAttributes: [NSAttributedString.Key: Any] = [
            .font: config.titleFont,
            .foregroundColor: UIColor.black
        ]
        let brandRect = CGRect(x: config.margins.left + 12, y: yPosition, width: contentWidth - 12, height: 26)
        brandName.pdfDraw(in: brandRect, withAttributes: brandAttributes)
        return drawHeaderSubtitle(yPosition: yPosition, contentWidth: contentWidth)
    }

    private func drawHeaderSubtitle(yPosition: CGFloat, contentWidth: CGFloat) -> CGFloat {
        var yPosition = yPosition
        let subtitle = String(localized: "Recovery Report", bundle: LanguageManager.appBundle)
        let subtitleAttributes: [NSAttributedString.Key: Any] = [
            .font: config.subheadingFont,
            .foregroundColor: UIColor.darkGray
        ]
        let subtitleRect = CGRect(x: config.margins.left + 12, y: yPosition + 26, width: contentWidth - 12, height: 16)
        subtitle.pdfDraw(in: subtitleRect, withAttributes: subtitleAttributes)
        yPosition += 50
        return yPosition
    }

    private func drawHeaderSessionInfo(session: HRVSession, yPosition: CGFloat, contentWidth: CGFloat) -> CGFloat {
        var yPosition = yPosition
        let infoText = headerSessionInfoText(session: session)
        let infoAttributes: [NSAttributedString.Key: Any] = [
            .font: config.bodyFont,
            .foregroundColor: UIColor.darkGray
        ]
        let infoRect = CGRect(x: config.margins.left, y: yPosition, width: contentWidth, height: 16)
        infoText.pdfDraw(in: infoRect, withAttributes: infoAttributes)
        yPosition += 18
        return yPosition
    }

    /// Age and sex, when the user has set them — the reference ranges elsewhere
    /// in the report are age- and sex-specific, so the reader needs to see which.
    private func drawHeaderDemographics(yPosition: CGFloat, contentWidth: CGFloat) -> CGFloat {
        var yPosition = yPosition
        let demographicParts = headerDemographicParts()
        if !demographicParts.isEmpty {
            let demographicText = demographicParts.joined(separator: "  •  ")
            let demographicAttr: [NSAttributedString.Key: Any] = [
                .font: config.captionFont,
                .foregroundColor: UIColor.gray
            ]
            let demographicRect = CGRect(x: config.margins.left, y: yPosition, width: contentWidth, height: 14)
            demographicText.pdfDraw(in: demographicRect, withAttributes: demographicAttr)
            yPosition += 16
        }

        yPosition += 7
        yPosition += 7
        return yPosition
    }

    private func headerDemographicParts() -> [String] {
        // User demographics row (age and sex if available)
        let settings = settingsProvider()
        var demographicParts: [String] = []
        if let age = settings.age {
            demographicParts.append(String(localized: "Age: \(age)", bundle: LanguageManager.appBundle))
        }
        if let sex = settings.biologicalSex, sex != .other {
            demographicParts.append(String(localized: "Sex: \(sex.displayName)", bundle: LanguageManager.appBundle))
        }
        return demographicParts
    }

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

    // MARK: - Metric Sections

    func drawTimeDomainSection(_ result: HRVAnalysisResult, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Time Domain HRV", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(timeDomainGridMetrics(result), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawFrequencyDomainSection(_ fd: FrequencyDomainMetrics, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Frequency Domain HRV", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(frequencyGridMetrics(fd), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawNonlinearSection(_ result: HRVAnalysisResult, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Nonlinear HRV", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(nonlinearGridMetrics(result), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawANSSection(_ ans: ANSMetrics, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "ANS Indexes", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(ansGridMetrics(ans), yPosition: y, pageRect: pageRect)
        return y + 8
    }

    func drawQualitySection(_ result: HRVAnalysisResult, session: HRVSession, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        var y = drawSectionHeading(String(localized: "Data Quality", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        y = drawCompactMetricsGrid(qualityGridMetrics(result, session: session), yPosition: y, pageRect: pageRect)
        drawQualityNote(y: y, pageRect: pageRect)
        return y + 30
    }

    /// The window caveat, printed under the grid so the numbers above are not
    /// read as whole-session figures.
    private func drawQualityNote(y: CGFloat, pageRect: CGRect) {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        // Add explanatory note
        let noteAttr: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        let noteText = String(localized: "Note: HRV metrics are calculated from a short analysis window selected for optimal data quality, not the full recording.", bundle: LanguageManager.appBundle)
        let noteRect = CGRect(x: config.margins.left, y: y + 4, width: contentWidth, height: 24)
        noteText.pdfDraw(in: noteRect, withAttributes: noteAttr)
    }

    func drawWindowSelectionSection(result: HRVAnalysisResult, series: RRSeries, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Analysis Window", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)
        let cardHeight: CGFloat = 70
        drawWindowCardBackground(y: y, height: cardHeight, contentWidth: contentWidth)
        var infoY = y + 10
        infoY = drawWindowTimeRange(result: result, series: series, infoY: infoY)
        infoY = drawWindowStats(result: result, infoY: infoY)
        drawWindowSelectionReason(result: result, infoY: infoY, contentWidth: contentWidth)
        return y + cardHeight + 10
    }

    private func drawWindowCardBackground(y: CGFloat, height: CGFloat, contentWidth: CGFloat) {
        let cardRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: height)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: cardRect, cornerRadius: 8).fill()
    }

    /// The window's clock times, read off the series' wall clock as the
    /// Overnight screen reads them, and its length.
    private func drawWindowTimeRange(result: HRVAnalysisResult, series: RRSeries, infoY: CGFloat) -> CGFloat {
        var infoY = infoY
        // Time range
        if let startMs = result.windowStartMs, let endMs = result.windowEndMs {
            let clock = LocalizedDateFormat.formatter(template: "jmm")
            let start = clock.string(from: series.wallClockTime(forTMs: startMs))
            let end = clock.string(from: series.wallClockTime(forTMs: endMs))
            let timeStr = "\(start) – \(end) (\(formatDurationMs(endMs - startMs)))"
            let timeAttr: [NSAttributedString.Key: Any] = [
                .font: config.bodyFont,
                .foregroundColor: UIColor.black
            ]
            String(localized: "Time Range: ", bundle: LanguageManager.appBundle).pdfDraw(at: CGPoint(x: config.margins.left + 10, y: infoY), withAttributes: [
                .font: config.captionFont,
                .foregroundColor: UIColor.gray
            ])
            timeStr.pdfDraw(at: CGPoint(x: config.margins.left + 70, y: infoY), withAttributes: timeAttr)
            infoY += 16
        }
        return infoY
    }

    /// Window mean HR and its stability, side by side in reading order.
    private func drawWindowStats(result: HRVAnalysisResult, infoY: CGFloat) -> CGFloat {
        var statsX = config.margins.left + 10
        statsX = drawWindowMeanHR(result: result, x: statsX, y: infoY)
        drawWindowStability(result: result, x: statsX, y: infoY)
        return infoY + 16
    }

    private func drawWindowMeanHR(result: HRVAnalysisResult, x: CGFloat, y infoY: CGFloat) -> CGFloat {
        var statsX = x
        if let meanHR = result.windowMeanHR {
            let hrStr = String(localized: "Window HR: \(String(format: "%.0f", locale: LanguageManager.appLocale, meanHR)) bpm", bundle: LanguageManager.appBundle)
            hrStr.pdfDraw(at: CGPoint(x: statsX, y: infoY), withAttributes: [
                .font: config.captionFont,
                .foregroundColor: UIColor.darkGray
            ])
            statsX += 100
        }
        return statsX
    }

    private func drawWindowStability(result: HRVAnalysisResult, x statsX: CGFloat, y infoY: CGFloat) {
        if let stability = result.windowHRStability {
            let stabilityLabel = stabilityLabelFor(stability)
            let stabStr = String(localized: "Stability: \(stabilityLabel) (CV: \(String(format: "%.2f", locale: LanguageManager.appLocale, stability)))", bundle: LanguageManager.appBundle)
            stabStr.pdfDraw(at: CGPoint(x: statsX, y: infoY), withAttributes: [
                .font: config.captionFont,
                .foregroundColor: stabilityColorFor(stability)
            ])
        }
    }

    private func drawWindowSelectionReason(result: HRVAnalysisResult, infoY: CGFloat, contentWidth: CGFloat) {
        // Selection reason, in the app's language
        if let reason = result.displayWindowSelectionReason, !reason.isEmpty {
            let reasonAttr: [NSAttributedString.Key: Any] = [
                .font: config.captionFont,
                .foregroundColor: UIColor.darkGray
            ]
            let reasonRect = CGRect(x: config.margins.left + 10, y: infoY, width: contentWidth - 20, height: 24)
            reason.pdfDraw(in: reasonRect, withAttributes: reasonAttr)
        }
    }

    func formatDurationMs(_ ms: Int64) -> String {
        PDFDurationText.minutesSeconds(Int(clamping: ms / 1000))
    }

    func stabilityLabelFor(_ cv: Double) -> String {
        let bundle = LanguageManager.appBundle
        if cv < 0.03 { return String(localized: "Excellent", bundle: bundle) }
        if cv < 0.05 { return String(localized: "Good", bundle: bundle) }
        if cv < 0.08 { return String(localized: "Fair", bundle: bundle) }
        return String(localized: "Variable", bundle: bundle)
    }

    func stabilityColorFor(_ cv: Double) -> UIColor {
        if cv < 0.03 { return config.secondaryColor }
        if cv < 0.05 { return config.primaryColor }
        if cv < 0.08 { return UIColor.orange }
        return config.accentColor
    }

    func drawFooter(pageNumber: Int, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) {
        let footerSize = drawPageFooterLine(pageNumber: pageNumber, pageRect: pageRect)
        drawWellnessDisclaimer(below: footerSize, pageRect: pageRect)
    }

    /// The centred "Emuqu • Page n • date" line. Returns its size so the
    /// disclaimer below can be positioned against it.
    private func drawPageFooterLine(pageNumber: Int, pageRect: CGRect) -> CGSize {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = LanguageManager.appLocale
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short
        let footer = String(localized: "Emuqu  •  Page \(pageNumber)  •  \(dateFormatter.string(from: Date()))", bundle: LanguageManager.appBundle)
        let footerAttributes: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]

        let footerSize = footer.size(withAttributes: footerAttributes)
        let footerRect = CGRect(
            x: (pageRect.width - footerSize.width) / 2,
            y: pageRect.height - config.margins.bottom + 15,
            width: footerSize.width,
            height: footerSize.height
        )
        footer.pdfDraw(in: footerRect, withAttributes: footerAttributes)
        return footerSize
    }

    private func drawWellnessDisclaimer(below footerSize: CGSize, pageRect: CGRect) {
        // Wellness disclaimer on EVERY page. The deep-dive pages
        // carry clinically-worded prose (VLF/inflammation, SpO2, illness
        // signals) and are shared externally; a single disclaimer on the
        // optional analysis-summary page is not enough (Summary preset and
        // the deep-dive pages could export with none).
        let disclaimer = String(localized: "For wellness and fitness use only. Not a medical device; not medical advice, diagnosis, or treatment.", bundle: LanguageManager.appBundle)
        let disclaimerAttributes: [NSAttributedString.Key: Any] = [
            .font: config.captionFont,
            .foregroundColor: UIColor.gray
        ]
        let disclaimerRect = CGRect(
            x: config.margins.left,
            y: pageRect.height - config.margins.bottom + 15 + footerSize.height + 1,
            width: pageRect.width - config.margins.left - config.margins.right,
            height: footerSize.height + 2
        )
        disclaimer.pdfDraw(in: disclaimerRect, withAttributes: disclaimerAttributes)
    }

    // MARK: - Auto-Pagination

    /// Ensure enough space remains on the current page; if not, end the current page and start a new one.
    func ensureSpace(needed: CGFloat, y: CGFloat, pageNumber: inout Int, context: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let bottomLimit = pageRect.height - config.margins.bottom - 20 // 20pt buffer for footer
        if y + needed > bottomLimit {
            drawFooter(pageNumber: pageNumber, in: context, pageRect: pageRect)
            pageNumber += 1
            PDFReadingDirection.beginPage(context)
            return config.margins.top
        }
        return y
    }

    // MARK: - Score Breakdown Section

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

// MARK: - File-scope helpers
//
// Each touches no instance state — including the computed properties —
// and calls nothing on the type, so none needs to be a method.

/// The "Recording: … (n beats)" line. A HealthKit summary import has no raw
/// beats, so it says so rather than printing "0.0 min (0 beats)" above
/// populated HR figures.
private func headerSessionInfoText(session: HRVSession) -> String {
    let dateFormatter = DateFormatter()
    dateFormatter.locale = LanguageManager.appLocale
    dateFormatter.dateStyle = .medium
    dateFormatter.timeStyle = .short

    let totalBeats = session.rrSeries?.points.count ?? 0
    let reportDate = session.endDate ?? session.startDate
    let infoText = totalBeats > 0
        ? String(localized: "Date: \(dateFormatter.string(from: reportDate))  •  Recording: \(String(format: "%.1f", locale: LanguageManager.appLocale, session.rrSeries?.durationMinutes ?? 0)) min (\(totalBeats) beats)", bundle: LanguageManager.appBundle)
        : String(localized: "Date: \(dateFormatter.string(from: reportDate))  •  Summary import (no raw beat data)", bundle: LanguageManager.appBundle)
    return infoText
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

/// The grid rows, as data. Which rows appear depends on what the analysis
/// produced, so the omissions live here rather than inside the drawing.
private func frequencyGridMetrics(_ fd: FrequencyDomainMetrics) -> [(String, String)] {
    var metrics: [(String, String)] = []

    if let vlf = fd.vlf {
        metrics.append(("VLF", String(format: "%.0f ms²", locale: LanguageManager.appLocale, vlf)))
    }
    metrics.append(("LF", String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.lf)))
    metrics.append(("HF", String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.hf)))
    if let ratio = fd.lfHfRatio {
        metrics.append(("LF/HF", String(format: "%.2f", locale: LanguageManager.appLocale, ratio)))
    }
    metrics.append((String(localized: "Total", bundle: LanguageManager.appBundle), String(format: "%.0f ms²", locale: LanguageManager.appLocale, fd.totalPower)))
    if let lfNu = fd.lfNu, let hfNu = fd.hfNu {
        metrics.append(("LF n.u.", String(format: "%.1f%%", locale: LanguageManager.appLocale, lfNu)))
        metrics.append(("HF n.u.", String(format: "%.1f%%", locale: LanguageManager.appLocale, hfNu)))
    }
    return metrics
}

/// The grid rows, as data. Each metric the result holds as an estimate is
/// marked as one; the triangular index appears only when the analysis made it.
private func timeDomainGridMetrics(_ result: HRVAnalysisResult) -> [(String, String)] {
    let td = result.timeDomain
    var metrics = [
        (String(localized: "Mean NN", bundle: LanguageManager.appBundle), String(format: "%.1f ms", locale: LanguageManager.appLocale, td.meanRR)),
        ("SDNN", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, td.sdnn), for: .sdnn)),
        ("RMSSD", String(format: "%.1f ms", locale: LanguageManager.appLocale, td.rmssd)),
        ("pNN50", result.markingEstimate(String(format: "%.1f%%", locale: LanguageManager.appLocale, td.pnn50), for: .pnn50)),
        (String(localized: "Mean HR", bundle: LanguageManager.appBundle), String(format: "%.0f bpm", locale: LanguageManager.appLocale, td.meanHR)),
        ("SDSD", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, td.sdsd), for: .sdsd))
    ]
    if let tri = td.triangularIndex {
        metrics.append(("HRV TI", String(format: "%.1f", locale: LanguageManager.appLocale, tri)))
    }
    return metrics
}

/// The grid rows, as data. SD1/SD2 are always present, marked when they are
/// estimates; the entropies and DFA exponents only appear when the analysis
/// produced them.
private func nonlinearGridMetrics(_ result: HRVAnalysisResult) -> [(String, String)] {
    let nl = result.nonlinear
    var metrics: [(String, String)] = [
        ("SD1", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, nl.sd1), for: .sd1)),
        ("SD2", result.markingEstimate(String(format: "%.1f ms", locale: LanguageManager.appLocale, nl.sd2), for: .sd2)),
        ("SD1/SD2", result.markingEstimate(String(format: "%.3f", locale: LanguageManager.appLocale, nl.sd1Sd2Ratio), for: .sd1Sd2Ratio))
    ]

    if let approxEntropy = nl.approxEntropy {
        metrics.append(("ApEn", String(format: "%.3f", locale: LanguageManager.appLocale, approxEntropy)))
    }
    if let sampleEntropy = nl.sampleEntropy {
        metrics.append(("SampEn", String(format: "%.3f", locale: LanguageManager.appLocale, sampleEntropy)))
    }
    if let a1 = nl.dfaAlpha1 {
        metrics.append(("DFA α1", String(format: "%.3f", locale: LanguageManager.appLocale, a1)))
    }
    if let a2 = nl.dfaAlpha2 {
        metrics.append(("DFA α2", String(format: "%.3f", locale: LanguageManager.appLocale, a2)))
    }
    return metrics
}

/// The grid rows, as data. Which rows appear depends on what the analysis
/// produced, so the omissions live here rather than inside the drawing.
private func ansGridMetrics(_ ans: ANSMetrics) -> [(String, String)] {
    var metrics: [(String, String)] = []

    if let stressIndex = ans.stressIndex {
        metrics.append((String(localized: "Stress Index", bundle: LanguageManager.appBundle), String(format: "%.1f", locale: LanguageManager.appLocale, stressIndex)))
    }
    if let pns = ans.pnsIndex {
        metrics.append((String(localized: "PNS Index", bundle: LanguageManager.appBundle), String(format: "%+.2f", locale: LanguageManager.appLocale, pns)))
    }
    if let sns = ans.snsIndex {
        metrics.append((String(localized: "SNS Index", bundle: LanguageManager.appBundle), String(format: "%+.2f", locale: LanguageManager.appLocale, sns)))
    }
    if let readiness = ans.readinessScore {
        metrics.append((String(localized: "HRV Readiness", bundle: LanguageManager.appBundle), String(format: "%.1f/10", locale: LanguageManager.appLocale, readiness)))
    }
    if let resp = ans.respirationRate {
        metrics.append((String(localized: "Resp Rate", bundle: LanguageManager.appBundle), String(format: "%.1f/min", locale: LanguageManager.appLocale, resp)))
    }
    return metrics
}

private func qualityGridMetrics(_ result: HRVAnalysisResult, session: HRVSession) -> [(String, String)] {
    // Calculate window duration for context
    let windowDurationMs = result.windowEndMs.map { end in
        result.windowStartMs.map { start in end - start } ?? 0
    } ?? 0
    let windowDurationMin = Double(windowDurationMs) / 60000.0
    let windowDurationStr = windowDurationMin > 0
        ? String(localized: "\(windowDurationMin, specifier: "%.1f") min", bundle: LanguageManager.appBundle)
        : "—"

    let metrics: [(String, String)] = [
        (String(localized: "Recorded Beats", bundle: LanguageManager.appBundle), "\(session.rrSeries?.points.count ?? 0)"),
        (String(localized: "Analysis Window", bundle: LanguageManager.appBundle), windowDurationStr),
        (String(localized: "Window Beats", bundle: LanguageManager.appBundle), result.cleanBeatCountText),
        (String(localized: "Artifacts", bundle: LanguageManager.appBundle), String(format: "%.1f%%", locale: LanguageManager.appLocale, result.artifactPercentage))
    ]
    return metrics
}
