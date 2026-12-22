import Foundation

/// The numbers a reply states, without the ones that are not measurements:
/// clock times, dates, years, ordinals, model names and small counts.
extension ReplyNumberGrounding {
    /// "4h12m", "4 h 12 min", "7 hours 30 minutes", "7時間30分", "7小时30分钟",
    /// "7시간 30분", "7 Stunden 30 Minuten": one duration, in minutes.
    private static let compoundDuration =
        #"(\d+)\s*(?:h(?:rs?|ours?)?|時間|小时|小時|个小时|個小時|시간|"# + localizedDurationWords("hours")
            + #")\s*(\d+)\s*(?:m(?:in(?:ute)?s?)?\b|分|분|(?:"# + localizedDurationWords("min") + #")(?!\p{L}))"#
    /// A pace as the app writes it, "8:33 /mi" or "5:20 per km": minutes and
    /// seconds per mile or kilometre.
    private static let statedPace = #"(?<![\d:])(\d{1,2}):(\d{2})\s*(?:/|min/|min per |per )\s*(mi|mile|km|kilomet)"#
    /// What may not come right before a number: a letter of an alphabet that
    /// writes digits into names ("H10", "α1", "v3", "SpO2"), a digit, dot,
    /// colon, slash, hyphen, en dash or comma. Kana, Han and Hangul may:
    /// Japanese, Chinese and Korean write a number straight after a word
    /// ("RMSSDは85ms").
    private static let notAfter = #"(?<![\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}\d.:/\-–,])"#
    /// One number as written: "4,090" is one number; "52,8" is a decimal comma.
    private static let numberBody = #"(?:\d{1,3}(?:,\d{3})+(?!\d)|\d+(?:,\d{1,2}(?!\d))?)(?:\.\d+)?"#
    /// A number, signed when a minus starts it ("-17.2", "−30"), and not
    /// followed by a digit, a colon, a decimal, or a slash and a digit
    /// ("3/5", "11/30"). "172/min" is a number with its unit.
    private static let statedNumberPattern = notAfter + #"(?:[-−](?=\d))?"# + numberBody + #"(?![\d:]|/\d|\.\d|,\d)"#
    /// Two numbers joined by a hyphen or en dash, "150-160" or "150–160": a
    /// range, both ends stated. A third hyphenated part makes it a date (year-month-day).
    private static let statedRange = notAfter + "(" + numberBody + #")\s?[-–]\s?("# + numberBody + #")(?![\d:]|[-–./]\d|,\d)"#
    /// Units after a small number that make it a measurement, not a count.
    /// A "/" opens a rate ("12/h").
    private static let measurementUnit =
        #"^\s*/?\s*(?:%|percent|bpm|ms|km|mi|miles?|kilomet|met|m\b|ft|feet|kg|lb|°|degrees|w\b|watts|kcal|cal|breaths|beats|min|minutes|hours?|h\b|sec|seconds|points?|"#
            + #"時間|个小时|個小時|小时|小時|시간|分|분|秒|초|キロ|公里|千米|킬로|マイル|英里|마일|フィート|英尺|피트|％|パーセント|퍼센트|点|점|度|℃|拍)"#
    /// After a number: a clock marker, an ordinal, a range's second number,
    /// or a period label ("30-day average", "7-night").
    private static let nonMeasurementAfter = #"^(?:\s*(?:am|pm|a\.m\.|p\.m\.|uhr)\b|st\b|nd\b|rd\b|th\b|-\d|-(?:day|night|week|month|year)s?\b)"#
    /// After a number in Japanese, Chinese or Korean: a year, month or day,
    /// or a clock hour ("22時", "22点30分", "10시"). "時間", "小时" and "시간"
    /// are hours of a duration; "72点" alone is a score.
    private static let cjkDateOrClockAfter = #"^\s*(?:年|月|日|号|號|년|월|일|時(?!間)|时|點|点(?=\s*(?:\d|半|整|钟))|시(?!간))"#
    /// Before a number: a clock hour, so the number is its minutes ("22時41分").
    private static let cjkClockHourBefore = #"(?:時|(?<!小)时|点|點|시)\s*$"#
    /// A month as a whole word: its full name or standard abbreviation
    /// ("Jan", "Sept."). "May" counts only capitalised: "may" is the verb
    /// ("-17 may mean"). Read case-insensitively otherwise, so "decreased"
    /// and "marks" are not months.
    private static let monthName =
        #"(?:\b(?i:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b\.?|(?-i:\bMay\b))"#
    /// A score out of a scale, "81/100", "4/5", "8.5 / 10", "72 out of
    /// 100": the score is stated, the scale is not. A slash with any other
    /// number after it is a date ("11/30") and states neither. "Out of 5"
    /// is left out: "3 out of 5 nights" is a count.
    private static let scaleScore = notAfter
        + #"(\d{1,3}(?:\.\d)?)(?:\s?/\s?(5|10|100)|\s+(?i:out\s+of)\s+(10|100))(?![\d/:]|[.,]\d)"#
    /// Before a number: a month day and a joining word, so the number is the
    /// second day of a range ("January 19 and 25", "Feb 3 to 9").
    private static let dateRangeBefore = monthName + #"\s+\d{1,2}(?:st|nd|rd|th)?\s*(?:and|to|through|until|–|-|&)\s*$"#

    /// Read from the digit form `SpelledNumberNormalizer` writes: a number
    /// spelled out ("sixty-two milliseconds", voice mode's form) is stated
    /// as its digits are, and digits in any script are read as ASCII digits
    /// (`DigitFolding`). Each number's `text` is its digit form, so a
    /// sentence is matched to its numbers by reading it again here.
    static func statedNumbers(in reply: String) -> [StatedNumber] {
        let reply = SpelledNumberNormalizer.normalizeWithRewrites(reply).text
        let spans = compoundDurations(in: reply) + groundingPaces(in: reply) + scaleScores(in: reply)
        let ranges = rangeEnds(in: reply).filter { end in !spans.contains { $0.range.overlaps(end.range) } }
        let taken = spans.map(\.range) + ranges.map(\.range)
        let plain = matchRanges(of: statedNumberPattern, in: reply).filter { match in !taken.contains { $0.overlaps(match) } }
        return spans.map(\.number) + ranges.compactMap(\.number) + plain.compactMap { statedNumber(at: $0, in: reply) }
    }

    /// The paces written in a source, in seconds per mile or kilometre as written.
    static func statedNumbers(inPacesOf text: String) -> [Double] {
        groundingPaces(in: DigitFolding.folded(text)).map(\.number.value)
    }

    /// Both ends of each hyphen or en-dash range, each read with the unit
    /// after the range ("150-160 bpm": 150 and 160, both in bpm). An end that
    /// is not a measurement has no number; its span is still taken.
    private static func rangeEnds(in reply: String) -> [(range: Range<String.Index>, number: StatedNumber?)] {
        guard let regex = DebugLogger.compiledPattern(statedRange) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).flatMap { match in
            let unitStart = Range(match.range, in: reply)?.upperBound
            return [1, 2].compactMap { Range(match.range(at: $0), in: reply) }.map { end in
                (range: end, number: statedNumber(at: end, in: reply, unitFrom: unitStart ?? end.upperBound))
            }
        }
    }

    /// Each score out of a scale of 5, 10 or 100 no larger than the scale,
    /// as the score alone; the scale is part of the span, so it is not read
    /// as a number of its own.
    private static func scaleScores(in reply: String) -> [(range: Range<String.Index>, number: StatedNumber)] {
        guard let regex = DebugLogger.compiledPattern(scaleScore) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { match in
            guard let whole = Range(match.range, in: reply), let scoreRange = Range(match.range(at: 1), in: reply),
                  let score = Double(reply[scoreRange]), let scale = capture(2, of: match, in: reply) ?? capture(3, of: match, in: reply),
                  score <= scale else { return nil }
            let decimals = reply[scoreRange].split(separator: ".").dropFirst().first?.count ?? 0
            return (whole, StatedNumber(text: String(reply[scoreRange]), value: score, halfStep: 0.5 * pow(10, -Double(decimals)), alternates: [], spanKind: .score))
        }
    }

    /// Each pace as seconds per mile (unit "/mi") or per kilometre ("/km").
    private static func groundingPaces(in reply: String) -> [(range: Range<String.Index>, number: StatedNumber)] {
        guard let regex = DebugLogger.compiledPattern(statedPace, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { match in
            guard let whole = Range(match.range, in: reply), let minutes = capture(1, of: match, in: reply),
                  let seconds = capture(2, of: match, in: reply), seconds < 60,
                  let perRange = Range(match.range(at: 3), in: reply) else { return nil }
            let unit = reply[perRange].lowercased().hasPrefix("mi") ? "/mi" : "/km"
            return (whole, StatedNumber(text: String(reply[whole]), value: minutes * 60 + seconds, halfStep: 0.5, alternates: [], unit: unit, spanKind: .pace))
        }
    }

    private static func compoundDurations(in reply: String) -> [(range: Range<String.Index>, number: StatedNumber)] {
        guard let regex = DebugLogger.compiledPattern(compoundDuration, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { match in
            guard let whole = Range(match.range, in: reply), let hours = capture(1, of: match, in: reply),
                  let minutes = capture(2, of: match, in: reply) else { return nil }
            let total = hours * 60 + minutes
            let number = StatedNumber(text: String(reply[whole]), value: total, halfStep: 0.5, alternates: [total / 60, total * 60], spanKind: .duration)
            return (whole, number)
        }
    }

    private static func capture(_ index: Int, of match: NSTextCheckingResult, in text: String) -> Double? {
        Range(match.range(at: index), in: text).flatMap { Double(text[$0]) }
    }

    private static func matchRanges(of pattern: String, in reply: String) -> [Range<String.Index>] {
        guard let regex = DebugLogger.compiledPattern(pattern) else { return [] }
        return regex.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).compactMap { Range($0.range, in: reply) }
    }

    /// The number at `range`, or nil when it is not a measurement. Its unit
    /// is read from `unitFrom`, by default right after it. A minus is
    /// written "-" in `text`.
    private static func statedNumber(at range: Range<String.Index>, in reply: String, unitFrom: String.Index? = nil) -> StatedNumber? {
        let text = String(reply[range]).replacingOccurrences(of: "−", with: "-")
        guard let value = groundingNumberValue(text) else { return nil }
        let after = String(reply[(unitFrom ?? range.upperBound)...].prefix(14))
        let before = String(reply[..<range.lowerBound].suffix(24))
        if isNotAMeasurement(value: value, text: text, before: before, after: after) { return nil }
        return StatedNumber(text: text, value: value, halfStep: roundingHalfStep(of: text, before: before), alternates: [], unit: unitWord(after: after.lowercased()))
    }

    /// Half a unit in the last place `text` shows (0.5 for "58", 0.05 for
    /// "32.0"), or half the step an approximate word before it rounds to
    /// ("about 820": 5). The verifier holds a claim to the same rounding.
    static func roundingHalfStep(of text: String, before: String) -> Double {
        let decimals = groundingNormalized(text).split(separator: ".").dropFirst().first?.count ?? 0
        return groundingApproximateStep(text: text, before: String(before.suffix(24))) ?? 0.5 * pow(10, -Double(decimals))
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

    /// "4,090" as 4090, "52,8" as 52.8, "-4,090" as -4090.
    private static func groundingNormalized(_ text: String) -> String {
        text.wholeMatch(of: #/-?\d{1,3}(?:,\d{3})+(?:\.\d+)?/#) != nil ? text.replacingOccurrences(of: ",", with: "") : text.replacingOccurrences(of: ",", with: ".")
    }

    private static func groundingNumberValue(_ text: String) -> Double? {
        Double(groundingNormalized(text))
    }

    /// A date part, clock time, ordinal or period label; a year without a
    /// unit; a small count. A negative number is never a count. `before`
    /// and `after` are as written: a month is told from "may" by its case.
    private static func isNotAMeasurement(value: Double, text: String, before: String, after: String) -> Bool {
        if isADatePartOrClock(before: before, after: after) || isAClockHour(before: before, after: after) { return true }
        if isADay(value, text: text), isBesideAMonth(before: before, after: after) || matches(dateRangeBefore, before) { return true }
        let wholeNumber = !groundingNormalized(text).contains(".")
        if wholeNumber, (1900 ... 2100).contains(value), !matches(measurementUnit, after) { return true }
        return wholeNumber && (0 ... 12).contains(value) && !makesASmallNumberAMeasurement(after)
    }

    /// Whether `after` makes a small whole number a measurement: any unit
    /// but an hour word of another language. "À 7 heures", "om 7 uur", "в 7
    /// часов" are as often a time of day as seven hours, and nothing in the
    /// sentence tells which, so such a number stays a count, as it is with
    /// no unit. A fraction or a number above 12 is checked in hours.
    private static func makesASmallNumberAMeasurement(_ after: String) -> Bool {
        if matches(measurementUnit, after) { return true }
        guard let unit = localizedUnit(openingWith: after.lowercased().drop { $0 == " " }) else { return false }
        return storedValueFactors(forUnit: unit) != storedValueFactors(forUnit: "hours")
    }

    /// Before a number: a word that only ever opens a time of day, "alle
    /// ore 23", "klockan 23.30", "kello 23,30", "klokken 23". Spanish "a
    /// las" also opens "llegó a las 165 pulsaciones", so it is not here.
    private static let clockOnlyBefore =
        #"(?<!\p{L})(?:alle\s+ore|kl\.|klokken|klokka|klockan|kello|klo|klukkan)\s*$"#

    /// A time of day: a number after `clockOnlyBefore` ("klockan 23 och").
    /// "Um 22 Uhr" is read by `nonMeasurementAfter`.
    private static func isAClockHour(before: String, after: String) -> Bool {
        matches(clockOnlyBefore, before)
    }

    private static func isADatePartOrClock(before: String, after: String) -> Bool {
        [nonMeasurementAfter, cjkDateOrClockAfter].contains { matches($0, after) } || matches(cjkClockHourBefore, before)
    }

    /// A date's shape: a whole, unsigned number from 1 to 31 is a day of the
    /// month written right before or after it ("17 May", "Jan 3").
    private static func isADay(_ value: Double, text: String) -> Bool {
        !text.contains("-") && value.rounded() == value && (1 ... 31).contains(value)
    }

    private static func isBesideAMonth(before: String, after: String) -> Bool {
        matches(#"^\s*"# + monthName, after) || matches(monthName + #"\s*$"#, before)
    }

    /// Units written in Japanese, Chinese or Korean, longest first, as the
    /// unit word the conversions read.
    private static let cjkUnits: [(written: String, unit: String)] = [
        ("時間", "hours"), ("个小时", "hours"), ("個小時", "hours"), ("小时", "hours"), ("小時", "hours"), ("시간", "hours"),
        ("分钟", "min"), ("分鐘", "min"), ("分", "min"), ("분", "min"), ("秒", "sec"), ("초", "sec"), ("キロ", "km"), ("公里", "km"),
        ("千米", "km"), ("킬로", "km"), ("マイル", "mi"), ("英里", "mi"), ("마일", "mi"), ("フィート", "ft"), ("英尺", "ft"),
        ("피트", "ft"), ("％", "%"), ("パーセント", "%"), ("퍼센트", "%")
    ]

    /// The unit written right after a number: "mi" in "3.96 mi", "%" in
    /// "92%", "km" in "3.96kmです", "/min" in "172/min", "hours" in "7時間"
    /// and in "7 Stunden".
    static func unitWord(after text: String) -> String {
        let trimmed = text.drop { $0 == " " }
        if let written = cjkUnits.first(where: { trimmed.hasPrefix($0.written) }) { return written.unit }
        if let localized = localizedUnit(openingWith: trimmed) { return localized }
        if trimmed.first == "%" { return "%" }
        let rate = trimmed.first == "/" ? "/" : ""
        return rate + String(trimmed.dropFirst(rate.count).prefix { $0 == "°" || ($0.isLetter && $0.isASCII) })
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let regex = DebugLogger.compiledPattern(pattern, options: [.caseInsensitive]) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
