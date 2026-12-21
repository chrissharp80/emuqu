// The plain-language readings the deep-dive pages print beside sleep, training-load,
// VO2max and vitals figures.

import Foundation
import PDFKit
import UIKit

extension DeepDiveReportRenderer {
    func interpretDeepSleep(deepPct: Double, deepMinutes: Int) -> String {
        let bundle = LanguageManager.appBundle
        if deepPct >= 20, deepMinutes >= 60 { return String(localized: "Excellent deep sleep — strong physical restoration", bundle: bundle) }
        if deepPct >= 15, deepMinutes >= 45 { return String(localized: "Good — meeting deep sleep needs", bundle: bundle) }
        if deepPct >= 10 { return String(localized: "Moderate — could benefit from more deep sleep (avoid alcohol, screen time before bed)", bundle: bundle) }
        return String(localized: "Low deep sleep — physical recovery may be compromised", bundle: bundle)
    }

    func interpretREMSleep(remPct: Double, remMinutes: Int) -> String {
        let bundle = LanguageManager.appBundle
        if remPct >= 22, remMinutes >= 90 { return String(localized: "Excellent REM — strong cognitive restoration", bundle: bundle) }
        if remPct >= 18, remMinutes >= 60 { return String(localized: "Good — meeting REM needs", bundle: bundle) }
        if remPct >= 12 { return String(localized: "Moderate — consider extending sleep duration to capture more REM cycles", bundle: bundle) }
        return String(localized: "Low REM — skill learning and emotional processing may be impaired", bundle: bundle)
    }

    /// CTL in TSS per day, graded by `CTLBands`.
    func interpretCTL(_ ctl: Double) -> String {
        let bundle = LanguageManager.appBundle
        if ctl > CTLBands.seriousAthleteAbove { return String(localized: "Very high fitness — serious endurance athlete level", bundle: bundle) }
        if ctl > CTLBands.wellTrainedAbove { return String(localized: "High training load — consistently well-trained volume", bundle: bundle) }
        if ctl > CTLBands.consistentAbove { return String(localized: "Moderate fitness — consistent training", bundle: bundle) }
        if ctl > CTLBands.buildingAbove { return String(localized: "Building fitness — keep consistent", bundle: bundle) }
        return String(localized: "Low fitness base — building from scratch or extended break", bundle: bundle)
    }

    /// The TrainingPeaks / Coggan Performance Manager ranges for CTL in TSS
    /// per day: about 20-40 building, 40-70 consistent recreational training,
    /// 70-100 well-trained amateur, over 100 serious endurance athlete.
    enum CTLBands {
        static let buildingAbove: Double = 20
        static let consistentAbove: Double = 40
        static let wellTrainedAbove: Double = 70
        static let seriousAthleteAbove: Double = 100
    }

    /// Descriptive copy, not risk prediction. Fatigue above fitness is read
    /// by the acute:chronic bands every other surface uses (`ACWRBand`).
    func interpretATL(_ atl: Double, ctl: Double) -> String {
        let bundle = LanguageManager.appBundle
        guard atl > ctl else { return String(localized: "Fatigue below fitness — you're recovering or tapering", bundle: bundle) }
        switch ACWRBand(ratio: atl / ctl) {
        case .sharpIncrease: return String(localized: "Fatigue far exceeds fitness — recent load is heavily outpacing your base", bundle: bundle)
        case .aboveUsual: return String(localized: "Fatigue elevated relative to fitness — recent load is above your usual range", bundle: bundle)
        case .belowUsual, .maintenance, .inRange: return String(localized: "Fatigue exceeds fitness — productive training zone if temporary", bundle: bundle)
        }
    }

    func interpretTSB(_ tsb: Double) -> String {
        let bundle = LanguageManager.appBundle
        if tsb > 25 { return String(localized: "Very fresh — possible detraining if sustained; ideal for race day", bundle: bundle) }
        if tsb > 5 { return String(localized: "Fresh and ready — good performance window", bundle: bundle) }
        // Fatigue starts where the advice gate's heavy-fatigue line does, so
        // this row and the report's advice describe the same TSB the same way.
        if tsb >= TrainingAdviceGate.heavyFatigueTSB { return String(localized: "Near neutral — balanced training/recovery", bundle: bundle) }
        if tsb > -30 { return String(localized: "Fatigued — productive overload zone if planned", bundle: bundle) }
        return String(localized: "Deeply fatigued — significant high strain, rest recommended", bundle: bundle)
    }

    /// Same five bands and labels as the Training Load screen (`ACWRBand`).
    /// Descriptive, not an injury-risk prediction; the Recovery Score does not
    /// use the ratio (Impellizzeri et al. 2020/2021).
    func interpretACWR(_ acr: Double) -> String {
        let band = ACWRBand(ratio: acr)
        return String(format: String(localized: "%@: %@", bundle: LanguageManager.appBundle), band.label, band.detail)
    }

    func interpretVO2Max(_ vo2: Double) -> String {
        let bundle = LanguageManager.appBundle
        if vo2 > 60 { return String(localized: "Elite — top-tier cardiovascular fitness", bundle: bundle) }
        if vo2 > 50 { return String(localized: "Excellent — well above average", bundle: bundle) }
        if vo2 > 40 { return String(localized: "Good — above average fitness", bundle: bundle) }
        if vo2 > 30 { return String(localized: "Fair — average range", bundle: bundle) }
        // Frame VO₂max as aerobic CAPACITY vs CTL's training LOAD so the
        // two labels don't read as a flat contradiction on the same report.
        return String(localized: "Aerobic capacity has room to grow — your CTL reflects training load, VO₂max your aerobic ceiling", bundle: bundle)
    }

    func assessVitalsPattern(_ vitals: PDFReportGenerator.VitalsData) -> String {
        let bundle = LanguageManager.appBundle
        let concerns = vitalsConcerns(vitals, bundle: bundle)
        if concerns.count >= 2 {
            // Not "consistent with early illness, overtraining, or
            // significant physiological stress … monitoring for symptoms". That is
            // screening language in a document the user hands to someone else, and
            // it trips the copy perimeter on `overtrain(ing)`.
            //
            // Editing this English literal without re-translating silently
            // de-localises it: the key no longer matches any catalogue entry and
            // all 16 locales fall back to English.
            // `scripts/check_localization_resolution.sh` fails the build if a
            // literal drifts from its key.
            return String(localized: "Multiple vitals are above your usual range (\(concerns.joined(separator: ", "))). Your recovery score already reflects them. A shift like this most often follows a hard session, a short night, heat, alcohol, or travel, and usually settles within a night or two.", bundle: bundle)
        }
        if concerns.count == 1 {
            return String(localized: "One vital is flagged (\(concerns[0])). Isolated elevation may be noise or a transient response, but if it persists for 2+ nights, it warrants attention. Your recovery score already reflects it.", bundle: bundle)
        }
        return vitalsWithinRangeSentence(vitals, bundle: bundle)
    }
}

/// No concern: name all three vitals only when all three were checked (a
/// respiratory rate with a baseline, a wrist-temperature deviation, SpO₂);
/// otherwise speak only for what was measured.
private func vitalsWithinRangeSentence(_ vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> String {
    guard vitals.respiratoryRateBaseline != nil, vitals.respiratoryRate != nil,
          vitals.wristTemperature != nil, vitals.oxygenSaturation != nil else {
        return String(localized: "Every vital measured last night is within your usual range. No systemic stress flagged.", bundle: bundle)
    }
    return String(localized: "Respiratory rate, wrist temperature and blood oxygen are within your usual ranges.", bundle: bundle)
}

/// Which vitals sit outside their band, named the way the summary reads them.
private func vitalsConcerns(_ vitals: PDFReportGenerator.VitalsData, bundle: Bundle) -> [String] {
    var concerns: [String] = []
    // One-sided, like the sub-scores (`VitalsScoring`): only a rate above
    // the baseline band or a wrist warmer than the normal band lowers the
    // score. A cool wrist or a slower breathing rate costs nothing.
    if let rr = vitals.respiratoryRate, let baseline = vitals.respiratoryRateBaseline,
       rr - baseline > ScoringWeights.Vitals.respiratoryRateBandBreathsPerMin {
        concerns.append(String(localized: "respiratory rate outside your baseline band", bundle: bundle))
    }
    if let temp = vitals.wristTemperature,
       temp > ScoringWeights.Vitals.temperatureBandNormalCelsius {
        concerns.append(String(localized: "wrist temperature outside your normal band", bundle: bundle))
    }
    if let spo2 = vitals.oxygenSaturation, spo2 < RecoveryVitals.concerningSpO2Below {
        concerns.append(String(localized: "low blood oxygen", bundle: bundle))
    }
    return concerns
}
