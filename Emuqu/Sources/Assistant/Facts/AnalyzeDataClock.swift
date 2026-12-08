import Foundation

/// Bedtimes and wake times as numbers `analyze_data` can average: minutes
/// after noon, so 12:30 AM is later than 11:30 PM.
enum AnalyzeDataClock {
    /// When the night's heart rate was lowest, which only a single night's lookup holds.
    static let analyzeNadirMetric = "overnight_nadir_at_iso"
    /// Each of those lookups reads a night's beats, so a long period gives its latest nights.
    static let analyzeNadirNights = 14
    /// The record fields that are a time of day.
    static let analyzeClockMetrics: Set<String> = ["in_bed_start_iso", "sleep_start_iso", "sleep_end_iso", analyzeNadirMetric]
    private static let analyzeDayMinutes = 1440.0

    static func analyzeClockAfterNoon(_ time: Date) -> Double {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        return Double(((clock.hour ?? 0) + 12) % 24 * 60 + (clock.minute ?? 0))
    }

    /// `minutes` moved by whole days to within half a day of `middle`.
    static func analyzeClockNear(_ middle: Double, _ minutes: Double) -> Double {
        middle + analyzeClockGap(minutes - middle)
    }

    /// The short way round the clock: 11:50 PM to 12:10 AM is 20 minutes.
    static func analyzeClockGap(_ minutes: Double) -> Double { minutes.remainder(dividingBy: analyzeDayMinutes) }

    /// Times placed within half a day of their middle, so 11:50 AM and
    /// 12:10 PM are 20 minutes apart whatever hours someone keeps.
    static func analyzeClockAroundMiddle(_ times: [Double]) -> [Double] {
        let angles = times.map { $0 / analyzeDayMinutes * 2 * Double.pi }
        let middle = atan2(angles.map(sin).reduce(0, +), angles.map(cos).reduce(0, +)) / (2 * Double.pi) * analyzeDayMinutes
        return times.map { analyzeClockNear(middle, $0) }
    }

    /// Minutes after noon as a 24-hour clock time, "22:50".
    static func analyzeClockText(_ minutes: Double) -> String {
        let total = ((Int(minutes.rounded()) + 720) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// A 24-hour "23:00" as minutes after noon.
    static func analyzeClockMinutes(_ text: String) -> Double? {
        guard let match = text.wholeMatch(of: #/(\d{1,2}):(\d{2})/#), let hour = Int(match.output.1), let minute = Int(match.output.2),
              hour < 24, minute < 60 else { return nil }
        return Double((hour + 12) % 24 * 60 + minute)
    }

    /// A record's figures that are a time of day.
    private static let analyzeClockFigures: Set<String> = ["mean", "median", "min", "max", "first_value", "last_value", "value", "value_a", "value_b"]
    /// Figures that mean nothing for a time of day.
    private static let analyzeClockOmitted: Set<String> = ["sum", "percent_change", "normal_range_low", "normal_range_high"]

    private static func analyzeClockField(_ key: String, _ field: FactValue) -> FactValue {
        if analyzeClockFigures.contains(key), case let .double(minutes) = field { return .string(analyzeClockText(minutes)) }
        return analyzeClockDisplay(field)
    }

    /// `value` with its times of day written as clock times; gaps and slopes
    /// stay in minutes.
    static func analyzeClockDisplay(_ value: FactValue) -> FactValue {
        switch value {
        case let .record(fields):
            let shown = fields.filter { !analyzeClockOmitted.contains($0.key) }
            return .record(Dictionary(uniqueKeysWithValues: shown.map { ($0, analyzeClockField($0, $1)) }))
        case let .list(items): return .list(items.map(analyzeClockDisplay))
        default: return value
        }
    }
}

// MARK: - Counting against a limit

extension AnalyzeDataReport {
    /// The limit a call names, in the metric's own unit; a clock time for a
    /// time of day. Nil when it is neither.
    static func analyzeDataLimit(_ text: String, metric: String) -> Double? {
        AnalyzeDataClock.analyzeClockMetrics.contains(metric) ? AnalyzeDataClock.analyzeClockMinutes(text) : Double(text).flatMap { $0.isFinite ? $0 : nil }
    }

    /// How many values lie on each side of `limit`, so no list is counted by eye.
    static func analyzeDataLimitFields(_ points: [AnalyzeDataPoint], limit: Double, metric: String) -> [String: FactValue] {
        let amounts = points.map(\.analyzeAmount)
        let isClock = AnalyzeDataClock.analyzeClockMetrics.contains(metric)
        let placed = isClock ? AnalyzeDataClock.analyzeClockNear(AnalyzeDataMath.analyzeDataMean(amounts) ?? limit, limit) : limit
        let (over, under) = isClock ? ("after", "before") : ("above", "below")
        return [
            "n_\(over)_limit": .integer(amounts.filter { $0 > placed }.count),
            "n_at_or_\(over)_limit": .integer(amounts.filter { $0 >= placed }.count),
            "n_\(under)_limit": .integer(amounts.filter { $0 < placed }.count),
            "n_at_or_\(under)_limit": .integer(amounts.filter { $0 <= placed }.count)
        ]
    }
}
