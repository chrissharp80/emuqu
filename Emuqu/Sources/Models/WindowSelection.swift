import Foundation

/// How a result's analysis window was chosen, with the numbers its English
/// reason line (`HRVAnalysisResult.windowSelectionReason`) names. Stored
/// beside that line, so the sentence and the window picker read typed values
/// and never parse prose; results saved before it was kept fall back to
/// `WindowSelectionReasonText`.
struct WindowSelection: Codable, Equatable, Sendable {
    enum Method: String, Codable, Sendable {
        case organizedRecovery, peakRMSSD, peakSDNN, peakTotalPower, manual, wholeRecording
        /// A method a newer build wrote.
        case unknown
    }

    let method: Method
    /// The selecting value in ms: RMSSD for organized recovery and manual
    /// selection, the peak metric (RMSSD or SDNN) for a peak.
    let valueMs: Double?
    /// DFA α1 of the window; nil when it was not computed.
    let alpha1: Double?
    let hrCVPercent: Double?
    /// The window's midpoint as a whole percent of the sleep episode.
    let positionPercent: Int?

    init(method: Method, valueMs: Double?, alpha1: Double?, hrCVPercent: Double?, positionPercent: Int?) {
        self.method = method
        self.valueMs = valueMs
        self.alpha1 = alpha1
        self.hrCVPercent = hrCVPercent
        self.positionPercent = positionPercent
    }

    /// No window was chosen; the whole recording was read.
    static let wholeRecording = WindowSelection(method: .wholeRecording, valueMs: nil, alpha1: nil, hrCVPercent: nil, positionPercent: nil)

    private enum CodingKeys: String, CodingKey {
        case method, valueMs, alpha1, hrCVPercent, positionPercent
    }

    /// A method this build does not know reads as `.unknown`, so a newer
    /// build's result still decodes.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = try container.decodeKnownIfPresent(Method.self, forKey: .method, unknown: .unknown) ?? .unknown
        valueMs = try container.decodeIfPresent(Double.self, forKey: .valueMs)
        alpha1 = try container.decodeIfPresent(Double.self, forKey: .alpha1)
        hrCVPercent = try container.decodeIfPresent(Double.self, forKey: .hrCVPercent)
        positionPercent = try container.decodeIfPresent(Int.self, forKey: .positionPercent)
    }
}

extension WindowSelection {
    /// The method the window picker names, nil for the default organized
    /// selection and for the whole recording. Nil for `.unknown`, which the
    /// caller reads from the stored line instead (`isKnown`).
    var windowMethod: WindowSelectionMethod? {
        switch method {
        case .manual: .custom
        case .peakTotalPower: .peakTotalPower
        case .peakSDNN: .peakSDNN
        case .peakRMSSD: .peakRMSSD
        case .organizedRecovery, .wholeRecording, .unknown: nil
        }
    }

    var isKnown: Bool { method != .unknown }

    /// The sentence in the app's language; nil for `.unknown` or when a
    /// number the sentence needs is missing.
    var localizedReason: String? {
        let b = LanguageManager.appBundle
        if method == .wholeRecording { return String(localized: "No consolidated recovery detected", bundle: b) }
        guard let numbers = displayNumbers else { return nil }
        switch method {
        case .organizedRecovery:
            return String(localized: "Organized recovery at \(numbers.position)% of the recording (RMSSD \(numbers.value) ms, α1 \(numbers.alpha1), HR CV \(numbers.cv)%)", bundle: b)
        case .manual:
            return String(localized: "Manual selection at \(numbers.position)% of the recording (RMSSD \(numbers.value) ms, α1 \(numbers.alpha1), HR CV \(numbers.cv)%)", bundle: b)
        case .peakRMSSD, .peakSDNN, .peakTotalPower:
            return String(localized: "Peak \(peakMetricName) at \(numbers.position)% of the recording (\(numbers.value) ms, α1 \(numbers.alpha1), HR CV \(numbers.cv)%)", bundle: b)
        case .wholeRecording, .unknown:
            return nil
        }
    }

    /// The peak metric's name as the stored line writes it
    /// (`WindowSelector.peakMetricDescription`).
    private var peakMetricName: String {
        switch method {
        case .peakSDNN: "SDNN"
        case .peakTotalPower: "SDNN (Total Power proxy)"
        default: "RMSSD"
        }
    }

    /// The numbers formatted as the legacy parser formats them; nil when one
    /// the sentence needs is missing.
    private var displayNumbers: DisplayNumbers? {
        guard let valueMs, let hrCVPercent, let positionPercent else { return nil }
        let alpha = alpha1.map { WindowSelectionReasonText.formatted($0, digits: 2) } ?? "—"
        return DisplayNumbers(
            value: WindowSelectionReasonText.formatted(valueMs, digits: 1), alpha1: alpha,
            cv: WindowSelectionReasonText.formatted(hrCVPercent, digits: 1), position: positionPercent
        )
    }

    /// The formatted numbers a reason line quotes.
    private struct DisplayNumbers {
        let value: String
        let alpha1: String
        let cv: String
        let position: Int
    }
}

/// Reads the window selector's stored English reason lines
/// (`WindowSelector.selectionReason`, `peakSelectionReason`,
/// `manualSelectionReason`) back into their numbers. Used only for results
/// saved without a `WindowSelection`.
enum WindowSelectionReasonText {
    private struct Numbers {
        let value: String
        let alpha1: String
        let cv: String
        let position: Int
    }

    static func localized(_ stored: String) -> String? {
        let b = LanguageManager.appBundle
        if stored == HRVAnalysisResult.wholeRecordingReason {
            return String(localized: "No consolidated recovery detected", bundle: b)
        }
        if stored.hasPrefix("Organized Recovery ("), let n = numbers(in: stored, valueAfter: "(RMSSD ") {
            return String(localized: "Organized recovery at \(n.position)% of the recording (RMSSD \(n.value) ms, α1 \(n.alpha1), HR CV \(n.cv)%)", bundle: b)
        }
        if stored.hasPrefix("Manual selection at "), let n = numbers(in: stored, valueAfter: "(RMSSD ") {
            return String(localized: "Manual selection at \(n.position)% of the recording (RMSSD \(n.value) ms, α1 \(n.alpha1), HR CV \(n.cv)%)", bundle: b)
        }
        if stored.hasPrefix("Peak "), let metric = peakMetric(in: stored),
           let n = numbers(in: stored, valueAfter: nil) {
            return String(localized: "Peak \(metric) at \(n.position)% of the recording (\(n.value) ms, α1 \(n.alpha1), HR CV \(n.cv)%)", bundle: b)
        }
        return nil
    }

    /// The measured value (after `valueAfter`, or the last "(" before
    /// " ms, α1=" when nil), α1, heart-rate CV and position in the recording.
    private static func numbers(in stored: String, valueAfter marker: String?) -> Numbers? {
        let rawValue = marker.flatMap { field(stored, after: $0, before: " ms") } ?? bracketedValue(in: stored)
        guard let value = rawValue.flatMap(Double.init),
              let rawAlpha = field(stored, after: "α1=", before: ","),
              let cv = field(stored, after: "CV ", before: "%").flatMap(Double.init),
              let position = positionPercent(in: stored) else { return nil }
        let alpha1 = Double(rawAlpha).map { formatted($0, digits: 2) } ?? "—"
        return Numbers(value: formatted(value, digits: 1), alpha1: alpha1, cv: formatted(cv, digits: 1), position: position)
    }

    /// "… at 52%" at the end, or "Manual selection at 52% (…".
    private static func positionPercent(in stored: String) -> Int? {
        if stored.hasPrefix("Manual selection at ") {
            return field(stored, after: "Manual selection at ", before: "%").flatMap { Int($0) }
        }
        guard let at = stored.range(of: ") at ", options: .backwards) else { return nil }
        return Int(stored[at.upperBound...].dropLast())
    }

    /// The metric named after "Peak ", up to the bracket that opens the
    /// numbers: "SDNN", "RMSSD", or "SDNN (Total Power proxy)" with its
    /// qualifier kept.
    private static func peakMetric(in stored: String) -> String? {
        guard let start = stored.range(of: "Peak "), let end = stored.range(of: " ms, α1="),
              start.upperBound <= end.lowerBound,
              let open = stored.range(of: " (", options: .backwards, range: start.upperBound ..< end.lowerBound)
        else { return nil }
        return String(stored[start.upperBound ..< open.lowerBound])
    }

    private static func bracketedValue(in stored: String) -> String? {
        guard let end = stored.range(of: " ms, α1="),
              let open = stored.range(of: "(", options: .backwards, range: stored.startIndex ..< end.lowerBound)
        else { return nil }
        return String(stored[open.upperBound ..< end.lowerBound])
    }

    private static func field(_ text: String, after start: String, before end: String) -> String? {
        guard let lower = text.range(of: start),
              let upper = text.range(of: end, range: lower.upperBound ..< text.endIndex) else { return nil }
        return String(text[lower.upperBound ..< upper.lowerBound])
    }

    /// The method a stored line was selected by, from the fixed English
    /// shapes `WindowSelector` writes (`peakSelectionReason`,
    /// `manualSelectionReason`). Nil for the default organized-recovery
    /// selection.
    static func method(_ reason: String?) -> WindowSelectionMethod? {
        guard let reason else { return nil }
        if reason.hasPrefix("Manual selection") { return .custom }
        if reason.hasPrefix("Peak SDNN (Total Power") { return .peakTotalPower }
        if reason.hasPrefix("Peak SDNN") { return .peakSDNN }
        if reason.hasPrefix("Peak RMSSD") { return .peakRMSSD }
        return nil
    }

    static func formatted(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).locale(LanguageManager.appLocale))
    }
}
