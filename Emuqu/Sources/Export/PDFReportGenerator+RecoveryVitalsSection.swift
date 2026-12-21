// Page 1's Recovery Vitals card: breathing rate, SpO2, wrist temperature
// and resting heart rate, only those the night recorded.

import Foundation
import PDFKit
import UIKit

extension PDFReportGenerator {
    func drawVitalsSection(vitals: VitalsData, yPosition: CGFloat, in _: UIGraphicsPDFRendererContext, pageRect: CGRect) -> CGFloat {
        let contentWidth = pageRect.width - config.margins.left - config.margins.right
        let y = drawSectionHeading(String(localized: "Recovery Vitals", bundle: LanguageManager.appBundle), yPosition: yPosition, pageRect: pageRect)

        // The caller draws this only when vitals.hasAnyData, and every one of
        // those readings makes a box, so there is at least one.
        let items = vitalsBoxes(vitals)
        let cardHeight: CGFloat = 56
        let cardRect = CGRect(x: config.margins.left, y: y, width: contentWidth, height: cardHeight)
        UIColor(white: 0.97, alpha: 1.0).setFill()
        UIBezierPath(roundedRect: cardRect, cornerRadius: 8).fill()

        drawStatBoxRow(items, y: y + 8, boxWidth: contentWidth / CGFloat(max(1, items.count)))
        return y + cardHeight + 10
    }

    /// Only the vitals the night actually recorded.
    private func vitalsBoxes(_ vitals: VitalsData) -> [(String, String, UIColor)] {
        var items: [(String, String, UIColor)] = []
        if let box = respiratoryRateBox(vitals) { items.append(box) }
        if let box = oxygenSaturationBox(vitals) { items.append(box) }
        if let box = wristTemperatureBox(vitals) { items.append(box) }
        if let box = restingHeartRateBox(vitals) { items.append(box) }
        return items
    }

    /// A wrist-temperature DEVIATION in the user's unit: °F converts with
    /// ×9/5 and no +32 offset, because it is a difference, not a reading.
    func wristTemperatureDeviationLabel(_ celsiusDelta: Double, fractionDigits: Int) -> String {
        let fahrenheit = settingsProvider().temperatureUnit == .fahrenheit
        let value = fahrenheit ? celsiusDelta * 9 / 5 : celsiusDelta
        return String(format: "%+.\(fractionDigits)f\(fahrenheit ? "°F" : "°C")", locale: LanguageManager.appLocale, value)
    }

    private func wristTemperatureBox(_ vitals: VitalsData) -> (String, String, UIColor)? {
        let title = String(localized: "Wrist Temp", bundle: LanguageManager.appBundle)
        if vitals.wristTemperatureLacksBaseline { return (title, "—", .darkGray) }
        guard let temp = vitals.wristTemperature else { return nil }
        // Honor the user's temperature unit (default is °F); a hardcoded
        // °C PDF disagrees with the in-app view.
        // Wrist temp is a DELTA from baseline, so convert with ×9/5 and
        // no +32 offset (matches SleepDetailV2View). The color threshold
        // stays on the raw °C delta — it's physiological, not display.
        let label = wristTemperatureDeviationLabel(temp, fractionDigits: 1)
        let color: UIColor = abs(temp) > 0.5 ? UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1) : .darkGray
        return (title, label, color)
    }
}

// File-scope helpers: each touches no instance state, including the
// computed properties, and calls nothing on the type, so none needs to be a
// method.

private func respiratoryRateBox(_ vitals: PDFReportGenerator.VitalsData) -> (String, String, UIColor)? {
    guard let rr = vitals.respiratoryRate else { return nil }
    var label = reportBreathsPerMinute(rr)
    if let baseline = vitals.respiratoryRateBaseline {
        let diff = rr - baseline
        if abs(diff) > 0.5 {
            label += String(format: " (%+.1f)", locale: LanguageManager.appLocale, diff)
        }
    }
    let color: UIColor = {
        guard let baseline = vitals.respiratoryRateBaseline else { return .darkGray }
        return rr > baseline + 2 ? UIColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1) : .darkGray
    }()
    return (String(localized: "Resp. Rate", bundle: LanguageManager.appBundle), label, color)
}

private func oxygenSaturationBox(_ vitals: PDFReportGenerator.VitalsData) -> (String, String, UIColor)? {
    guard let spo2 = vitals.oxygenSaturation else { return nil }
    var label = String(format: "%.0f%%", locale: LanguageManager.appLocale, spo2)
    if let spo2Min = vitals.oxygenSaturationMin {
        label += String(format: " (min %.0f%%)", locale: LanguageManager.appLocale, spo2Min)
    }
    let color: UIColor = spo2 < RecoveryVitals.concerningSpO2Below ? UIColor(red: 0.8, green: 0.3, blue: 0.3, alpha: 1) : .darkGray
    return (String(localized: "SpO2", bundle: LanguageManager.appBundle), label, color)
}

private func restingHeartRateBox(_ vitals: PDFReportGenerator.VitalsData) -> (String, String, UIColor)? {
    guard let rhr = vitals.restingHeartRate else { return nil }
    let label = String(format: "%.0f bpm", locale: LanguageManager.appLocale, rhr)
    return (String(localized: "Resting HR", bundle: LanguageManager.appBundle), label, .darkGray)
}
