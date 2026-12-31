import Foundation
import PDFKit
import UIKit

/// The body sections of the PDF report and the charts inside them: the
/// Poincaré plot, the PSD graph, the tachogram, the metric grids and the
/// score-breakdown blocks.
///
/// It needs six members of the generator — the config, the settings
/// provider, and four drawing primitives that live in
/// `PDFReportGenerator+SectionPrimitives` and belong to the generator's own
/// vocabulary.
///
/// Holds its owner strongly and is built on demand by the generator — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
struct ReportSectionRenderer {
    let generator: PDFReportGenerator

    var config: PDFReportGenerator.Config { generator.config }
    var settingsProvider: () -> UserSettings { generator.settingsProvider }

    func drawSectionHeading(_ text: String, yPosition: CGFloat, pageRect: CGRect) -> CGFloat {
        generator.drawSectionHeading(text, yPosition: yPosition, pageRect: pageRect)
    }

    func drawCompactMetricsGrid(
        _ metrics: [(String, String)], yPosition: CGFloat, pageRect: CGRect
    ) -> CGFloat {
        generator.drawCompactMetricsGrid(metrics, yPosition: yPosition, pageRect: pageRect)
    }

    func diagnosticColorForScore(_ score: Double) -> UIColor {
        generator.overnight.diagnosticColorForScore(score)
    }
}

// MARK: - Page frame: the header block on page one, the footer and disclaimer on every page, and the page break

extension ReportSectionRenderer {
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
}

/// The "Recording: … (n beats)" line. A HealthKit summary import has no raw
/// beats, so it says so rather than printing "0.0 min (0 beats)" above
/// populated HR figures.
private func headerSessionInfoText(session: HRVSession) -> String {
    let totalBeats = session.rrSeries?.points.count ?? 0
    let span = reportSessionSpan(start: session.startDate, end: session.endDate)
    let infoText = totalBeats > 0
        ? String(localized: "Date: \(span)  •  Recording: \(String(format: "%.1f", locale: LanguageManager.appLocale, session.rrSeries?.durationMinutes ?? 0)) min (\(totalBeats) beats)", bundle: LanguageManager.appBundle)
        : String(localized: "Date: \(span)  •  Summary import (no raw beat data)", bundle: LanguageManager.appBundle)
    return infoText
}

/// The recording from start to end in the app's language, "Dec 21, 2026,
/// 7:58 PM – Dec 22, 2026, 1:51 AM": a night spans two dates, and its end
/// alone dates it by the morning it was read. The start alone when it has no
/// end yet.
func reportSessionSpan(start: Date, end: Date?) -> String {
    let formatter = DateIntervalFormatter()
    formatter.locale = LanguageManager.appLocale
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    guard let end, end > start else { return formatter.string(from: start, to: start) }
    return formatter.string(from: start, to: end)
}
