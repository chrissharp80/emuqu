import Foundation

/// The numbers a reply states, without the ones that are not measurements:
/// clock times, dates, years, ordinals, model names and small counts.
extension ReplyNumberGrounding {
    /// "4h12m", "4 h 12 min", "7 hours 30 minutes": one duration, in minutes.
    private static let compoundDuration = #"(\d+)\s*h(?:rs?|ours?)?\s*(\d+)\s*m(?:in(?:ute)?s?)?\b"#
    /// A pace as the app writes it, "8:33 /mi" or "5:20 per km": minutes and
    /// seconds per mile or kilometre.
    private static let statedPace = #"(?<![\d:])(\d{1,2}):(\d{2})\s*(?:/|min/|min per |per )\s*(mi|mile|km|kilomet)"#
    /// A number not glued to a letter, digit, dot, colon, slash or comma
    /// before it. "4,090" is one number; "52,8" is a decimal comma.
    private static let statedNumberPattern = #"(?<![\p{L}\d.:/\-,])(?:\d{1,3}(?:,\d{3})+(?!\d)|\d+(?:,\d{1,2}(?!\d))?)(?:\.\d+)?(?![\d:/]|\.\d|,\d)"#
    /// Units after a small number that make it a measurement, not a count.
    private static let measurementUnit = #"^\s*(?:%|percent|bpm|ms|km|mi|miles?|kilomet|met|m\b|ft|feet|kg|lb|°|degrees|w\b|watts|kcal|cal|breaths|beats|min|minutes|hours?|h\b|sec|seconds|points?)"#
    /// After a number: a clock marker, an ordinal, a range's second number,
    /// or a period label ("30-day average", "7-night").
    private static let nonMeasurementAfter = #"^(?:\s*(?:am|pm|a\.m\.|p\.m\.)\b|st\b|nd\b|rd\b|th\b|-\d|-(?:day|night|week|month|year)s?\b)"#
    private static let monthName = #"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?"#
    /// Before a number: a month day and a joining word, so the number is the
    /// second day of a range ("January 19 and 25", "Feb 3 to 9").
    private static let dateRangeBefore = monthName + #"\s+\d{1,2}(?:st|nd|rd|th)?\s*(?:and|to|through|until|–|-|&)\s*$"#

    static func statedNumbers(in reply: String) -> [StatedNumber] {
        let spans = compoundDurations(in: reply) + groundingPaces(in: reply)
        let taken = spans.map(\.range)
        let plain = plainMatches(in: reply).filter { match in !taken.contains { $0.overlaps(match) } }
        return spans.map(\.number) + plain.compactMap { statedNumber(at: $0, in: reply) }
    }

    /// The paces written in a source, in seconds per mile or kilometre as written.
    static func statedNumbers(inPacesOf text: String) -> [Double] {
        groundingPaces(in: text).map(\.number.value)
    }

    /// Each pace as seconds per mile (unit "/mi") or per kilometre ("/km").
    private static func groundingPaces(in reply: String) -> [(range: Range<String.Index>, number: StatedNumber)] {
        guard let regex = DebugLogger.compiledPattern(statedPace, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { match in
            guard let whole = Range(match.range, in: reply), let minutes = capture(1, of: match, in: reply),
                  let seconds = capture(2, of: match, in: reply), seconds < 60,
                  let perRange = Range(match.range(at: 3), in: reply) else { return nil }
            let unit = reply[perRange].lowercased().hasPrefix("mi") ? "/mi" : "/km"
            return (whole, StatedNumber(text: String(reply[whole]), value: minutes * 60 + seconds, halfStep: 0.5, alternates: [], unit: unit))
        }
    }

    private static func compoundDurations(in reply: String) -> [(range: Range<String.Index>, number: StatedNumber)] {
        guard let regex = DebugLogger.compiledPattern(compoundDuration, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { match in
            guard let whole = Range(match.range, in: reply), let hours = capture(1, of: match, in: reply),
                  let minutes = capture(2, of: match, in: reply) else { return nil }
            let total = hours * 60 + minutes
            let number = StatedNumber(text: String(reply[whole]), value: total, halfStep: 0.5, alternates: [total / 60, total * 60])
            return (whole, number)
        }
    }

    private static func capture(_ index: Int, of match: NSTextCheckingResult, in text: String) -> Double? {
        Range(match.range(at: index), in: text).flatMap { Double(text[$0]) }
    }

    private static func plainMatches(in reply: String) -> [Range<String.Index>] {
        guard let regex = DebugLogger.compiledPattern(statedNumberPattern) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { Range($0.range, in: reply) }
    }

    /// The number at `range`, or nil when it is not a measurement.
    private static func statedNumber(at range: Range<String.Index>, in reply: String) -> StatedNumber? {
        let text = String(reply[range])
        guard let value = groundingNumberValue(text) else { return nil }
        let after = String(reply[range.upperBound...].prefix(14)).lowercased()
        let before = String(reply[..<range.lowerBound].suffix(24)).lowercased()
        if isNotAMeasurement(value: value, text: text, before: before, after: after) { return nil }
        let decimals = groundingNormalized(text).split(separator: ".").dropFirst().first?.count ?? 0
        let step = groundingApproximateStep(text: text, before: before) ?? 0.5 * pow(10, -Double(decimals))
        return StatedNumber(text: text, value: value, halfStep: step, alternates: [], unit: unitWord(after: after))
    }

    /// Words that say the number after them is rounded.
    private static let approximateBefore = #"(?:about|around|roughly|nearly|almost|approximately|close to|just over|just under|~)\s*$"#

    /// Half a step of the rounding an approximate whole number shows: "about
    /// 820 feet" is to the nearest 10, "about 1,500" to the nearest 100. Nil
    /// for a number not marked approximate, or not ending in zero.
    private static func groundingApproximateStep(text: String, before: String) -> Double? {
        let digits = groundingNormalized(text)
        guard !digits.contains("."), digits.hasSuffix("0"), digits.count >= 2, matches(approximateBefore, before) else { return nil }
        let zeros = digits.reversed().prefix { $0 == "0" }.count
        return 0.5 * pow(10, Double(min(zeros, 2, digits.count - 1)))
    }

    /// "4,090" as 4090, "52,8" as 52.8.
    private static func groundingNormalized(_ text: String) -> String {
        text.wholeMatch(of: #/\d{1,3}(?:,\d{3})+(?:\.\d+)?/#) != nil ? text.replacingOccurrences(of: ",", with: "") : text.replacingOccurrences(of: ",", with: ".")
    }

    private static func groundingNumberValue(_ text: String) -> Double? {
        Double(groundingNormalized(text))
    }

    private static func isNotAMeasurement(value: Double, text: String, before: String, after: String) -> Bool {
        if matches(nonMeasurementAfter, after) || matches(monthName + #"\s*$"#, before) || matches(#"^\s*"# + monthName, after) { return true }
        if value <= 31, matches(dateRangeBefore, before) { return true }
        let wholeNumber = !groundingNormalized(text).contains(".")
        if wholeNumber, (1900 ... 2100).contains(value), !matches(measurementUnit, after) { return true }
        return wholeNumber && value <= 12 && !matches(measurementUnit, after)
    }

    /// The unit written right after a number: "mi" in "3.96 mi", "%" in "92%".
    private static func unitWord(after text: String) -> String {
        let trimmed = text.drop { $0 == " " }
        if trimmed.first == "%" { return "%" }
        return String(trimmed.prefix { $0.isLetter || $0 == "°" })
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let regex = DebugLogger.compiledPattern(pattern, options: [.caseInsensitive]) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
