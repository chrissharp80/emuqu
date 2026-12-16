import Foundation

/// Where the maximum heart rate in use came from (section 9.4).
enum VO2MaxHeartRateSource: String, Codable, Sendable {
    case maximalTest
    case typedOrAccepted
    case ageFormula

    var sd: Double {
        switch self {
        case .maximalTest: 3
        case .typedOrAccepted: 5
        case .ageFormula: 10
        }
    }
}

/// The person's maximum heart rate setting as the estimate reads it.
struct VO2MaxHeartRateSetting: Codable, Equatable, Sendable {
    /// The app's setting; nil when blank.
    var value: Int?
    var source: VO2MaxHeartRateSource
    /// When the value was set or accepted.
    var setOn: Date?
    /// The highest reading answered "No".
    var highestRefused: Double?
}

/// Section 9.4: the one maximum used everywhere in the estimate.
enum VO2MaxHeartRatePolicy {
    static let yearlyDecline = 0.7
    static let secondsPerYear = 365.25 * 86_400

    /// The setting, or the age formula when blank. A set value applies as set
    /// from its date on; for workouts before it, 0.7 bpm per year is added.
    static func value(_ setting: VO2MaxHeartRateSetting, birthday: Date?, on day: Date, calendar: Calendar) -> Double? {
        if let value = setting.value {
            let yearsBefore = setting.setOn.map { max(0, $0.timeIntervalSince(day) / secondsPerYear) } ?? 0
            return Double(value) + yearlyDecline * yearsBefore
        }
        guard let birthday, let age = MaxHeartRate.age(from: birthday, to: day, calendar: calendar) else { return nil }
        return Double(MaxHeartRate.tanaka(age: age))
    }

    static func sd(_ setting: VO2MaxHeartRateSetting) -> Double {
        setting.value == nil ? VO2MaxHeartRateSource.ageFormula.sd : setting.source.sd
    }
}

/// Section 9.4, asking: a 15 s mean made only of chest-strap data at least
/// 1 bpm above the maximum, and a second one, not overlapping it and within
/// 3 bpm of it, inside the same 60 s. In each window the strap reads above the
/// maximum for at least 10 of the 15 seconds. Wrist readings never count.
enum VO2MaxHeartRateQuestion {
    static let window = 15
    static let span = 60
    static let minimumAboveSeconds = 10
    static let agreement = 3.0

    /// The number to offer, rounded to a whole beat, or nil.
    static func offeredReading(_ readings: [VO2HeartRateReading], maximum: Double) -> Int? {
        let strap = strapSeconds(readings)
        let windows = qualifyingWindows(strap, maximum: maximum)
        var best: Double?
        for (index, first) in windows.enumerated() {
            for second in partners(of: first, after: index, in: windows) where abs(second.mean - first.mean) <= agreement {
                best = max(best ?? 0, max(first.mean, second.mean))
            }
        }
        return best.map { Int($0.rounded()) }
    }

    /// Windows that start after `first` ends and end within its 60 s. The
    /// windows are in start order, so the scan stops at the first too late.
    static func partners(of first: Window, after index: Int, in windows: [Window]) -> [Window] {
        Array(windows[(index + 1)...].lazy
            .prefix { $0.start + window <= first.start + span }
            .filter { $0.start >= first.start + window })
    }

    /// Per-second strap values keyed by second.
    static func strapSeconds(_ readings: [VO2HeartRateReading]) -> [Int: Double] {
        var seconds: [Int: Double] = [:]
        for reading in readings where !reading.isWrist && !reading.isSpan {
            seconds[Int(reading.start.rounded(.down))] = reading.bpm
        }
        return seconds
    }

    struct Window: Equatable {
        var start: Int
        var mean: Double
    }

    /// Every 15 s window, starting at any second, whose strap mean is at least
    /// 1 bpm above the maximum with 10 or more seconds above it.
    static func qualifyingWindows(_ seconds: [Int: Double], maximum: Double) -> [Window] {
        guard let first = seconds.keys.min(), let last = seconds.keys.max() else { return [] }
        return (first ... max(first, last - window + 1)).compactMap { start in
            let values = (start ..< start + window).compactMap { seconds[$0] }
            guard !values.isEmpty else { return nil }
            let mean = values.reduce(0, +) / Double(values.count)
            let above = values.filter { $0 > maximum }.count
            return mean >= maximum + 1 && above >= minimumAboveSeconds ? Window(start: start, mean: mean) : nil
        }
    }
}
