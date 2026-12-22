// Page 1's Training Load card: fitness, fatigue, form and ACWR.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
    func drawTrainingLoadSection(training: TrainingContext, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Training Load", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)

        let cardHeight: CGFloat = 56
        let cardRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: cardHeight)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: cardRect, cornerRadius: 8).fill()

        drawStatBoxRow(trainingLoadBoxes(training), y: y + 8, boxWidth: contentWidth / 4)
        return y + cardHeight + 10
    }

    /// CTL / ATL / TSB / ACWR, with TSB coloured by Friel's productive range.
    private func trainingLoadBoxes(_ training: TrainingContext) -> [(String, String, UIColor)] {
        let tsbColor: UIColor = {
            if training.tsb > 10 { return UIColor(red: 0.3, green: 0.6, blue: 0.4, alpha: 1) }
            if training.tsb > -10 { return UIColor.darkGray }
            return UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1)
        }()

        let acwrStr: String = {
            guard let acr = training.acuteChronicRatio else { return reportMissingValue }
            return String(format: "%.2f", locale: LanguageManager.appLocale, acr)
        }()

        let row: [(String, String, UIColor)] = [
            (String(localized: "Fitness (CTL)", bundle: LanguageManager.appBundle), String(format: "%.0f", locale: LanguageManager.appLocale, training.ctl), config.primaryColor),
            (String(localized: "Fatigue (ATL)", bundle: LanguageManager.appBundle), String(format: "%.0f", locale: LanguageManager.appLocale, training.atl), UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1)),
            (String(localized: "Form (TSB)", bundle: LanguageManager.appBundle), String(format: "%.0f", locale: LanguageManager.appLocale, training.tsb), tsbColor),
            ("ACWR", acwrStr, UIColor.darkGray)
        ]
        return row
    }
}
