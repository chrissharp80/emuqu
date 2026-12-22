// Page 1's Sleep Analysis card: total, efficiency, awake and in-bed, and
// the deep / REM / light stages with each one's share of the night.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
    func drawSleepAnalysisSection(sleep: SleepData, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Sleep Analysis", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)

        let hasStages = sleep.deepSleepMinutes != nil || sleep.remSleepMinutes != nil
        let cardHeight: CGFloat = hasStages ? 100 : 56
        let cardRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: cardHeight)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: cardRect, cornerRadius: 8).fill()

        let boxWidth = contentWidth / 4
        drawStatBoxRow(sleepSummaryBoxes(sleep), y: y + 8, boxWidth: boxWidth)
        if hasStages {
            drawStatBoxRow(sleepStageBoxes(sleep), y: y + 52, boxWidth: boxWidth)
        }
        return y + cardHeight + 10
    }

    /// Total, efficiency, awake and in-bed. Efficiency reads "Not measured"
    /// when the night's wake was not measured.
    private func sleepSummaryBoxes(_ sleep: SleepData) -> [(String, String, UIColor)] {
        // Rounded (not floored) so page 1 and "What This Means" agree on efficiency.
        let efficiencyStr = sleep.sleepEfficiency.map { "\(Int($0.rounded()))%" }
            ?? String(localized: "Not measured", bundle: LanguageManager.appBundle)
        // A night whose wake was measured (efficiency known) prints its awake
        // time, "0m" included; only an unmeasured one reads as missing.
        let awakeMeasured = sleep.sleepEfficiency != nil || sleep.awakeMinutes > 0
        let awakeStr = awakeMeasured ? reportHoursMinutes(sleep.awakeMinutes) : reportMissingValue
        let inBedStr = reportHoursMinutes(sleep.inBedMinutes)
        let row1: [(String, String, UIColor)] = [
            (String(localized: "Total Sleep", bundle: LanguageManager.appBundle), sleep.totalSleepFormatted, config.primaryColor),
            (String(localized: "Efficiency", bundle: LanguageManager.appBundle), efficiencyStr, Self.efficiencyColor(sleep.sleepEfficiency)),
            (String(localized: "Awake", bundle: LanguageManager.appBundle), awakeStr, UIColor.darkGray),
            (String(localized: "In Bed", bundle: LanguageManager.appBundle), inBedStr, UIColor.darkGray)
        ]
        return row1
    }

    /// Green at 85% or more, amber below, grey when not measured.
    private static func efficiencyColor(_ efficiency: Double?) -> UIColor {
        guard let efficiency else { return UIColor.darkGray }
        return efficiency >= 85 ? UIColor(red: 0.3, green: 0.6, blue: 0.4, alpha: 1) : UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1)
    }
}

// File-scope helpers: each touches no instance state, including the
// computed properties, and calls nothing on the type, so none needs to be a
// method.

/// Deep / REM / Light, each with its share of the night.
private func sleepStageBoxes(_ sleep: PDFReportGenerator.SleepData) -> [(String, String, UIColor)] {
    let deepStr = sleep.deepSleepFormatted ?? reportMissingValue
    let remStr = reportHoursMinutes(sleep.remSleepMinutes)
    let deepPct = stageShare(sleep.deepSleepMinutes, of: sleep.totalSleepMinutes)
    let remPct = stageShare(sleep.remSleepMinutes, of: sleep.totalSleepMinutes)
    let coreStr = lightSleepFormatted(sleep)
    let row2: [(String, String, UIColor)] = [
        ("\(String(localized: "Deep", bundle: LanguageManager.appBundle))\(deepPct)", deepStr, UIColor(red: 0.3, green: 0.4, blue: 0.7, alpha: 1)),
        ("REM\(remPct)", remStr, UIColor(red: 0.5, green: 0.3, blue: 0.6, alpha: 1)),
        (String(localized: "Light", bundle: LanguageManager.appBundle), coreStr, UIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)),
        ("", "", .clear)
    ]
    return row2
}

/// " (27%)", or empty when the stage or the night is missing.
private func stageShare(_ stageMinutes: Int?, of totalMinutes: Int) -> String {
    guard let stageMinutes, totalMinutes > 0 else { return "" }
    return String(format: " (%.0f%%)", locale: LanguageManager.appLocale, Double(stageMinutes) / Double(totalMinutes) * 100)
}

/// "Light" is core + unspecified.
///
/// `totalSleepMinutes` already EXCLUDES awake (see
/// SleepResolver: total = deep+core+rem+unspecified, inBed = total+awake).
/// Subtracting `awakeMinutes` here would double-exclude it AND drop the
/// `unspecified` bucket, so Deep+REM+Light would sum to ~90% of total (the
/// ~35 min unspecified vanishes). `total - deep - rem` matches the
/// on-screen SleepDetailV2View, so the three bars sum to 100%.
/// Both deep and REM must be measured: a missing stage counted as 0 would
/// read as light sleep (as in the deep-dive's light-sleep row).
private func lightSleepFormatted(_ sleep: PDFReportGenerator.SleepData) -> String {
    guard sleep.totalSleepMinutes > 0, let deep = sleep.deepSleepMinutes, let rem = sleep.remSleepMinutes else { return reportMissingValue }
    let core = sleep.totalSleepMinutes - deep - rem
    guard core > 0 else { return reportMissingValue }
    return reportHoursMinutes(core)
}
