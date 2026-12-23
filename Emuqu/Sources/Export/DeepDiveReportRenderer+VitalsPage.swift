// The vitals deep-dive page: respiratory rate, blood oxygen, wrist temperature and
// resting heart rate, and the combined pattern they make.

import Foundation
import PDFKit
import UIKit

extension DeepDiveReportRenderer {
    func drawDeepVitalsAnalysis(
        vitals: PDFReportGenerator.VitalsData,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = drawDeepDiveSectionTitle(String(localized: "Recovery Vitals — Complete Analysis", bundle: bundle), yPosition: yPosition, pageRect: pageRect)
        y = drawWrappedText(
            String(localized: "Recovery vitals are physiological signals collected by Apple Watch during sleep. Unlike HRV (which reflects autonomic tone), vitals shift with broader physiological load — hard training, alcohol, heat, altitude, and sometimes the start of an illness. Elevated vitals lower the score even when HRV looks good, because they can move when HRV has not.", bundle: bundle),
            style: .explanation, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect

        )
        for metric in vitalsRows(vitals: vitals, bundle: bundle) {
            y = drawMetricWithExplanation(
                metric, y: y, contentWidth: contentWidth,
                pageNumber: &pageNumber, context: context, pageRect: pageRect
            )
        }
        y = drawCombinedVitalsPattern(vitals: vitals, pageNumber: &pageNumber, yPosition: y, in: context, pageRect: pageRect)
        return y + 10
    }

    private func drawCombinedVitalsPattern(
        vitals: PDFReportGenerator.VitalsData,
        pageNumber: inout Int,
        yPosition: CGFloat,
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let bundle = LanguageManager.appBundle
        var y = ensureSpace(needed: 40, y: yPosition, pageNumber: &pageNumber, context: context, pageRect: pageRect)
        let pattern = assessVitalsPattern(vitals)
        guard !pattern.isEmpty else { return y }
        y = drawSubsectionHeading(String(localized: "Combined Vitals Pattern", bundle: bundle), yPosition: y, pageRect: pageRect)
        return drawWrappedText(pattern, style: .body, y: y, contentWidth: contentWidth, pageNumber: &pageNumber, context: context, pageRect: pageRect)
    }

    private func vitalsRows(vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> [DeepDiveMetric] {
        [
            respiratoryRateRow(vitals: vitals, bundle: bundle),
            oxygenSaturationRow(vitals: vitals, bundle: bundle),
            wristTemperatureRow(vitals: vitals, unit: generator.settingsProvider().temperatureUnit, bundle: bundle),
            restingHeartRateRow(vitals: vitals, bundle: bundle)
        ].compactMap { $0 }
    }

    private func respiratoryRateRow(vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> DeepDiveMetric? {
        guard let rr = vitals.respiratoryRate else { return nil }
        return DeepDiveMetric(
            name: String(localized: "Respiratory Rate", bundle: bundle),
            value: reportBreathsPerMinute(rr, keeping: { Self.respiratoryRateInterpretation(rr: $0, vitals: vitals, bundle: bundle) }),
            explanation: respiratoryRateExplanation(rr: rr, vitals: vitals, bundle: bundle),
            interpretation: Self.respiratoryRateInterpretation(rr: rr, vitals: vitals, bundle: bundle)
        )
    }

    /// Against a known baseline the deviation is what matters (and what the
    /// score penalises); without one, absolute breaths/min read on the score's
    /// population window (`ScoringWeights.Vitals`, 12–18): above it the score
    /// deducts, below it it dings gently.
    static func respiratoryRateInterpretation(rr: Double, vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> String {
        guard let baseline = vitals.respiratoryRateBaseline else {
            if rr < ScoringWeights.Vitals.respiratoryRatePopulationMinBPM { return String(localized: "Low", bundle: bundle) }
            if rr <= 16 { return String(localized: "Normal range", bundle: bundle) }
            return rr <= ScoringWeights.Vitals.respiratoryRatePopulationMaxBPM
                ? String(localized: "Upper normal", bundle: bundle)
                : String(localized: "Elevated", bundle: bundle)
        }
        let diff = rr - baseline
        if diff > 2 { return String(localized: "Elevated above baseline — lowers the Vitals part of your recovery score", bundle: bundle) }
        if diff > 1 { return String(localized: "Slightly above baseline — lowers the Vitals part a little", bundle: bundle) }
        return String(localized: "At or below baseline — no concerns", bundle: bundle)
    }
}

/// The explanation reads differently once a personal baseline exists — with
/// one it can talk about deviation, without one only about population range.
private func respiratoryRateExplanation(rr: Double, vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> String {
    var explanation = String(localized: "Overnight breathing rate from Apple Watch accelerometer. Normal adult range during sleep: 12–20 breaths/min. ", bundle: bundle)
    if let baseline = vitals.respiratoryRateBaseline {
        let diff = rr - baseline
        explanation += String(localized: "Your baseline: \(String(format: "%.1f", locale: LanguageManager.appLocale, baseline)) br/min. Current deviation: \(String(format: "%+.1f", locale: LanguageManager.appLocale, diff)) br/min. ", bundle: bundle)
        explanation += String(localized: "An increase >2 breaths/min above your personal baseline is flagged as elevated. It most often follows hard exercise, alcohol, altitude or anxiety, and sometimes comes with the start of a respiratory illness; in prospective studies most such alerts were not confirmed infections (PPV roughly 4–10%).", bundle: bundle)
    } else {
        explanation += String(localized: "Overnight respiratory rate rises with respiratory infection and has been studied as an early signal, but in prospective use most alerts built on it are not confirmed infections (PPV roughly 4–10%). Read an elevation as a prompt to watch.", bundle: bundle)
    }
    return explanation
}

private func oxygenSaturationRow(vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let spo2 = vitals.oxygenSaturation else { return nil }
    let average = "\(reportNumber(spo2, fractionDigits: 0, keeping: { oxygenSaturationReading($0, bundle: bundle) }))%"
    let label = vitals.oxygenSaturationMin.map {
        String(localized: "\(average) (min: \(String(format: "%.0f%%", locale: LanguageManager.appLocale, $0)))", bundle: bundle)
    } ?? average
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Blood Oxygen (SpO₂)", bundle: bundle), value: label,
        explanation: String(localized: "Peripheral oxygen saturation measured by Apple Watch pulse oximetry. Normal range: 95–100%. Values 93–95% may be normal at altitude. Sustained readings below 93% at sea level fall outside the typical range and are worth discussing with a clinician. During sleep, brief dips are common; sustained low readings are worth tracking and bringing up at your next medical appointment. When SpO₂ drops below 95%, the recovery score is penalized by −10 points.", bundle: bundle),
        interpretation: oxygenSaturationReading(spo2, bundle: bundle)
    )
}

/// The score's SpO₂ rule: below `RecoveryVitals.concerningSpO2Below` costs
/// a flat 10 points.
func oxygenSaturationReading(_ spo2: Double, bundle: Bundle) -> String {
    spo2 < RecoveryVitals.concerningSpO2Below
        ? String(localized: "Below 95% — flat -10 score penalty applied", bundle: bundle)
        : String(localized: "Within typical range", bundle: bundle)
}

/// The deviation in the user's temperature unit, as page 1 prints it. A
/// reading with no baseline to set it against shows no number: the raw value
/// is offset from 36.5 °C, not from the user.
private func wristTemperatureRow(
    vitals: PDFReportGenerator.VitalsData, unit: TemperatureUnit, bundle: Bundle
) -> DeepDiveReportRenderer.DeepDiveMetric? {
    let temp = vitals.wristTemperature
    guard temp != nil || vitals.wristTemperatureLacksBaseline else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Wrist Temperature Deviation", bundle: bundle), value: temp.map { wristTemperatureLabel($0, unit: unit) } ?? "—",
        explanation: wristTemperatureExplanation(unit: unit, bundle: bundle),
        interpretation: temp.map { wristTemperatureInterpretation($0, bundle: bundle) }
            ?? String(localized: "No baseline yet", bundle: bundle)
    )
}

/// A wrist-temperature deviation in `unit`, to one decimal as the app shows
/// it, or more where one decimal would print it in another band. °F converts
/// with ×9/5 and no +32 offset, because it is a difference, not a reading.
func wristTemperatureLabel(_ celsiusDelta: Double, unit: TemperatureUnit) -> String {
    let shown = unit.convert(celsiusDelta)
    let digits = reportFractionDigits(shown, from: 1, keeping: {
        wristTemperatureInterpretation($0 / unit.convert(1), bundle: LanguageManager.appBundle)
    })
    return String(format: "%+.\(digits)f\(unit.symbol)", locale: LanguageManager.appLocale, shown)
}

/// A band edge stated in °C, in `unit`: 0.3 °C reads "0.54°F".
func wristTemperatureThreshold(_ celsius: Double, unit: TemperatureUnit) -> String {
    "\(String(format: "%g", locale: LanguageManager.appLocale, unit.convert(celsius)))\(unit.symbol)"
}

/// The row's explanation, with the score's band edges in the unit the
/// deviation is printed in.
func wristTemperatureExplanation(unit: TemperatureUnit, bundle: Bundle) -> String {
    let typical = wristTemperatureThreshold(ScoringWeights.Vitals.temperatureBandNormalCelsius, unit: unit)
    let notable = wristTemperatureThreshold(ScoringWeights.Vitals.temperatureBandMildCelsius, unit: unit)
    let sustained = wristTemperatureThreshold(ScoringWeights.Vitals.temperatureBandModerateCelsius, unit: unit)
    return String(localized: "Deviation from your personal overnight wrist temperature baseline (Apple Watch Series 8+). Typical fluctuations are ±\(typical). Increases above \(notable) are common after alcohol, a warm room or hard exercise, around ovulation (menstrual cycle), and sometimes with the start of an illness. Sustained increases above \(sustained) are worth flagging, though illness is only one of several explanations. This is a deviation, not absolute temperature — it's calibrated to your personal norm, making it more sensitive than a thermometer reading. In the recovery score it is one of the inputs to the Vitals part (15%): the further it runs more than \(typical) above your baseline, the lower that part. A cooler reading costs nothing.", bundle: bundle)
}

/// Bands match the score: only warmth above baseline counts against it.
func wristTemperatureInterpretation(_ temp: Double, bundle: Bundle) -> String {
    let bands = ScoringWeights.Vitals.self
    if temp > bands.temperatureBandModerateCelsius { return String(localized: "Substantially elevated — lowers the Vitals part of your recovery score; persistent increases worth checking", bundle: bundle) }
    if temp > bands.temperatureBandMildCelsius { return String(localized: "Elevated — lowers the Vitals part of your recovery score; track trend", bundle: bundle) }
    if temp > bands.temperatureBandNormalCelsius { return String(localized: "Mildly elevated — slightly lowers the Vitals part of your recovery score; track trend", bundle: bundle) }
    if temp < -bands.temperatureBandNormalCelsius { return String(localized: "Below baseline — common with cold exposure or low metabolic rate", bundle: bundle) }
    return String(localized: "Within typical fluctuation range", bundle: bundle)
}

/// Where a resting HR sits for adults (`AdultRestingHRBands`); the score
/// never grades the absolute value.
func restingHRRangeText(_ rhr: Double, bundle: Bundle) -> String {
    if rhr < AdultRestingHRBands.athleticBelow { return String(localized: "Athletic range for adults.", bundle: bundle) }
    if rhr < AdultRestingHRBands.commonBelow { return String(localized: "Within the 60–70 bpm range common in adults.", bundle: bundle) }
    if rhr < AdultRestingHRBands.upperNormalBelow { return String(localized: "Upper-normal for adults.", bundle: bundle) }
    return String(localized: "High for adults.", bundle: bundle)
}

/// Adult resting heart rate, in bpm: under 60 athletic, 60-70 common, 70-80
/// upper-normal, 80 and over high. The report's wording names these numbers.
enum AdultRestingHRBands {
    static let athleticBelow: Double = 60
    static let commonBelow: Double = 70
    static let upperNormalBelow: Double = 80
}

/// What the recovery score does with the figure, by its source: only the
/// strap's sleep HR is read against the baseline; Apple Health's resting HR
/// is shown, not scored; a figure of unknown source makes no claim.
func restingHRSourceText(_ source: PDFReportGenerator.VitalsData.RestingHRSource, bundle: Bundle) -> String {
    switch source {
    case .strapSleep:
        String(localized: "The recovery score reads it against your own recent baseline, not the absolute value.", bundle: bundle)
    case .appleResting:
        String(localized: "This is Apple Health's resting heart rate, shown for reference; the recovery score does not use it.", bundle: bundle)
    case .unknown:
        String(localized: "What matters is how it compares with your own recent baseline.", bundle: bundle)
    }
}

/// The night's resting HR, explained as the recovery score reads it: only
/// the strap's sleeping HR is compared with the baseline
/// (`RecoveryVitals.keepingOnlyStrapSleepHR`).
func restingHeartRateRow(vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> DeepDiveReportRenderer.DeepDiveMetric? {
    guard let rhr = vitals.restingHeartRate else { return nil }
    return DeepDiveReportRenderer.DeepDiveMetric(
        name: String(localized: "Resting Heart Rate", bundle: bundle), value: "\(reportNumber(rhr, fractionDigits: 0, keeping: { restingHRRangeText($0, bundle: bundle) })) bpm",
        explanation: String(localized: "Your resting heart rate for the night: the sleeping heart rate from your strap recording when there is one, otherwise Apple Health's resting heart rate. A personal biomarker — absolute values vary widely (40–80 bpm is normal for adults). What matters is YOUR trend: an increase of >5 bpm from your baseline is common with accumulated fatigue, dehydration, stress or alcohol, and sometimes with an oncoming illness. RHR typically decreases with improved cardiovascular fitness. In the recovery score, only the sleeping heart rate from your strap is compared with your own baseline, and one above it lowers the Vitals part (15%). Apple Health's resting heart rate is shown here but not scored.", bundle: bundle),
        interpretation: "\(restingHRRangeText(rhr, bundle: bundle)) \(restingHRSourceText(vitals.restingHRSource, bundle: bundle))"
    )
}
