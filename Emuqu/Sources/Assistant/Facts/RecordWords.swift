import Foundation

/// A clock time or a limit a question names: "at 3am", "over eight hours".
enum RecordWords {
    /// A limit to count by, in the unit the metric is stored in.
    struct Limit: Equatable {
        let amount: Double
        let isBelow: Bool
    }

    private static let numberWords = [
        "one": 1.0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    /// Number words as digits: "seven and a half" is 7.5, "fifty five" is 55.
    static func withDigits(_ text: String) -> String {
        var out: [String] = []
        let spelled = text.lowercased().replacingOccurrences(of: "half an hour", with: "30 minutes").replacingOccurrences(of: "an hour", with: "1 hour")
        for word in spelled.replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init) {
            guard let value = numberWords[word] else {
                out.append(word)
                continue
            }
            if value < 10, let tens = out.last.flatMap(Double.init), tens >= 20, tens.truncatingRemainder(dividingBy: 10) == 0 {
                out[out.count - 1] = digits(tens + value)
            } else {
                out.append(digits(value))
            }
        }
        return out.joined(separator: " ").replacing(#/(\d+) and a half/#) { "\($0.output.1).5" }
    }

    private static func digits(_ value: Double) -> String { String(Int(value)) }

    private struct ClockFound {
        let range: Range<String.Index>
        var hour: Int?
        var minute = 0
        var mark = ""
    }

    private static func clockFound(in digits: String) -> ClockFound? {
        let clockTime = #/\b(?:at |around |about |before |after |by )?(\d{1,2})(?::(\d{2}))? ?(a\.?m\b\.?|p\.?m\b\.?|o'?clock|in the morning|this morning|at night)|\b(?:at|around|before|after|by) (\d{1,2})(?::(\d{2}))?\b(?! ?(?:hours|minutes|bpm|percent|%|miles|k|km|/))|\bmidnight\b/#
        return digits.firstMatch(of: clockTime).map { found in
            ClockFound(
                range: found.range, hour: (found.output.1 ?? found.output.4).flatMap { Int($0) },
                minute: (found.output.2 ?? found.output.5).flatMap { Int($0) } ?? 0, mark: found.output.3.map(String.init) ?? ""
            )
        }
    }

    /// Minutes after midnight of the clock time named. With no "am" or "pm",
    /// the hour as it falls in a night: 7 to 11 in the evening, the rest after midnight.
    static func clock(in text: String, isMorning: Bool = false) -> Int? {
        guard let found = clockFound(in: withDigits(text)) else { return nil }
        guard let hour = found.hour else { return 0 }
        guard (1 ... 12).contains(hour) else { return nil }
        let saysMorning = isMorning || (found.mark.hasPrefix("a") && found.mark != "at night") || found.mark.hasSuffix("morning")
        let isEvening = found.mark.hasPrefix("p") || (!saysMorning && (7 ... 11).contains(hour))
        return (hour % 12 + (isEvening ? 12 : 0)) * 60 + found.minute
    }

    /// The question without its clock time, so "3am on Feb 20" still names a day.
    static func withoutClock(_ text: String) -> String {
        let digits = withDigits(text)
        return clockFound(in: digits).map { digits.replacingCharacters(in: $0.range, with: "") } ?? digits
    }

    static func isBefore(_ text: String) -> Bool { text.lowercased().contains(#/\b(before|by|earlier than)\b/#) }

    /// The limit in "how many nights over eight hours": a number with a unit,
    /// or one right after "over" or "under". A date's number is neither.
    static func limit(in text: String, for measure: RecordQuestion.Measure) -> Limit? {
        let digits = withDigits(text)
        let united = #/\b(\d+(?:\.\d+)?) ?(hours?|hrs?|minutes?|mins?|miles?|mi\b|k\b|km|kilometers?|bpm|ms\b|percent|%|watts?|feet|ft\b|meters?)/#
        let compared = #/\b(?:over|above|more than|at least|under|below|less than|fewer than|lower than|higher than|hit|reach|reached) (?:a |an )?(\d+(?:\.\d+)?)\b(?!\.\d| ?(?:days?|nights?|weeks?|months?|years?)\b)/#
        let isBelow = digits.contains(#/\b(under|below|less than|fewer than|shorter than|lower than)\b/#)
        let found = digits.firstMatch(of: united).map { (String($0.output.1), String($0.output.2)) } ?? digits.firstMatch(of: compared).map { (String($0.output.1), "") }
        guard let found, let amount = Double(found.0) else { return nil }
        return scaled(amount, unit: found.1, measure: measure).map { Limit(amount: $0, isBelow: isBelow) }
    }

    private static func scaled(_ amount: Double, unit: String, measure: RecordQuestion.Measure) -> Double? {
        let metric = measure.metric ?? ""
        let seconds: Double? = unit.hasPrefix("h") ? 3600 : unit.hasPrefix("min") ? 60 : nil
        if metric.hasSuffix("_minutes") { return seconds.map { amount * $0 / 60 } ?? (amount <= 14 ? amount * 60 : amount) }
        if metric == "duration_sec" { return seconds.map { amount * $0 } }
        if metric == "distance_m" { return unit.hasPrefix("mi") ? amount * 1609.344 : unit.hasPrefix("k") ? amount * 1000 : unit.hasPrefix("meter") ? amount : nil }
        if metric == "elevation_gain_m" { return unit.hasPrefix("f") ? amount * 0.3048 : unit.hasPrefix("meter") ? amount : nil }
        return [.pace, .wristTemp].contains(measure) || seconds != nil ? nil : amount
    }
}
