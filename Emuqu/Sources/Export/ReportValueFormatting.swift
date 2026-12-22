// How the reports print a value they lack, a breathing rate and a duration,
// in the app's language.

import Foundation
import PDFKit
import UIKit

/// What a report prints for a value it does not have. A dash reads the same
/// in every language.
let reportMissingValue = "—"

/// "7.2 br/min" in the app's language.
func reportBreathsPerMinute(_ rate: Double) -> String {
    String(format: String(localized: "%.1f br/min", bundle: LanguageManager.appBundle), locale: LanguageManager.appLocale, rate)
}

/// "15.96 br/min" where one decimal would print the rate in another band
/// (`reportNumber`).
func reportBreathsPerMinute(_ rate: Double, keeping band: (Double) -> String) -> String {
    let digits = reportFractionDigits(rate, from: 1, keeping: band)
    let format = String(localized: "%.1f br/min", bundle: LanguageManager.appBundle)
        .replacingOccurrences(of: "%.1f", with: "%.\(digits)f")
    return String(format: format, locale: LanguageManager.appLocale, rate)
}

/// "1h 23m" or "45m" in the app's language, or the missing-value dash.
func reportHoursMinutes(_ minutes: Int?) -> String {
    guard let minutes else { return reportMissingValue }
    return LocalizedDuration.hoursMinutes(minutes: minutes)
}

/// The most fraction digits a report prints to keep a value in its band.
let reportMaxFractionDigits = 6

/// `value` printed with `fractionDigits` or more, so the printed number reads
/// in the same band as the value itself: 0.8497 prints "0.8497" beside "Below
/// 0.85", not "0.850". `band` names the band a value reads in.
func reportNumber(_ value: Double, fractionDigits: Int, keeping band: (Double) -> String) -> String {
    let digits = reportFractionDigits(value, from: fractionDigits, keeping: band)
    return String(format: "%.\(digits)f", locale: LanguageManager.appLocale, value)
}

/// `value` with its sign, printed so it reads in the same band as the value
/// (`reportNumber`): "+0.26", "−23".
func reportSignedNumber(_ value: Double, fractionDigits: Int, keeping band: (Double) -> String) -> String {
    let digits = reportFractionDigits(value, from: fractionDigits, keeping: band)
    return String(format: "%+.\(digits)f", locale: LanguageManager.appLocale, value)
}

/// The fewest fraction digits, from `fractionDigits` up, at which `value` as
/// printed reads in the same band as `value`.
func reportFractionDigits(_ value: Double, from fractionDigits: Int, keeping band: (Double) -> String) -> Int {
    guard value.isFinite else { return fractionDigits }
    let target = band(value)
    for digits in fractionDigits ..< reportMaxFractionDigits where band(reportPrinted(value, fractionDigits: digits)) == target {
        return digits
    }
    return reportMaxFractionDigits
}

/// `value` as `%.Nf` prints it, read back: the number a reader sees.
func reportPrinted(_ value: Double, fractionDigits: Int) -> Double {
    Double(String(format: "%.\(fractionDigits)f", locale: Locale(identifier: "en_US_POSIX"), value)) ?? value
}
