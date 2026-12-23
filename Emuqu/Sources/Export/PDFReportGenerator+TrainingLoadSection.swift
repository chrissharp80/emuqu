// Page 1's Training Load card: fitness, fatigue, form and ACWR.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
    /// `moment` says which point in time the numbers are from
    /// (`reportLoadMoment`).
    func drawTrainingLoadSection(training: TrainingContext, moment: String, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let heading = "\(String(localized: "Training Load", bundle: LanguageManager.appBundle)) · \(moment)"
        let y = drawSectionHeading(heading, yPosition: yPosition, pageRect: pageRect)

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
            return reportNumber(acr, fractionDigits: 2, keeping: { deepDive.interpretACWR($0) })
        }()

        let row: [(String, String, UIColor)] = [
            (String(localized: "Fitness (CTL)", bundle: LanguageManager.appBundle), reportNumber(training.ctl, fractionDigits: 0, keeping: { deepDive.interpretCTL($0) }), config.primaryColor),
            (String(localized: "Fatigue (ATL)", bundle: LanguageManager.appBundle), reportNumber(training.atl, fractionDigits: 0, keeping: { deepDive.interpretATL($0, ctl: training.ctl) }), UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1)),
            (String(localized: "Form (TSB)", bundle: LanguageManager.appBundle), reportSignedNumber(training.tsb, fractionDigits: 0, keeping: { deepDive.interpretTSB($0) }), tsbColor),
            ("ACWR", acwrStr, UIColor.darkGray)
        ]
        return row
    }
}

/// Which moment a report's training load is from: the live load's "Live ·
/// updated 12:47" when the report shows it (`TrainingLoad.disclosure`), else
/// the load saved with the reading, which runs through the day before it.
func reportLoadMoment(live: TrainingLoadRegistry.TrainingLoad?) -> String {
    live?.disclosure ?? String(localized: "saved with this reading, through the day before", bundle: LanguageManager.appBundle)
}
