import Foundation

/// Every number a reply states about the user's data must come from the data
/// the model was given this turn: the live-state block, the conversation, and
/// each tool result. A number is grounded when it matches one of those values
/// at the precision the reply shows, converted only into the unit written
/// after it ("3.96 mi" may be metres in miles, "60 ms" is only milliseconds),
/// or when it is the difference or percent change of two numbers the same
/// reply grounded. Averages, totals and trends are not recomputed here: the
/// app computes them (`analyze_data`), so they arrive as tool values. Each
/// loosening widens what a coincidental match lets through, so the rules stay
/// this narrow (Proof-Carrying Numbers, arXiv 2509.06902, Lemma 5.4).
///
/// Dates, clock times, years and small counts are not checked: they are not
/// the measurements a wrong answer invents.
enum ReplyNumberGrounding {
    /// One number the reply states, as written and as a value.
    struct StatedNumber: Equatable {
        let text: String
        let value: Double
        /// Half a unit in the last place the reply shows: 0.5 for "58", 0.05 for "32.0".
        let halfStep: Double
        /// Other readings of the same span: "4h12m" is also 252 minutes.
        let alternates: [Double]
        /// The unit word written after the number, lowercased; empty when none.
        var unit: String = ""
    }

    /// The stated numbers no source accounts for.
    static func ungrounded(in reply: String, sources: [String]) -> [StatedNumber] {
        let values = groundingSourceValues(sources)
        let stated = statedNumbersAboutTheUser(in: reply)
        let grounded = stated.filter { isGrounded($0, by: values) }
        return stated.filter { number in
            !grounded.contains(number) && !isDerived(number, from: grounded)
        }
    }

    /// `text` without the sentences that state any of `numbers`, the rest
    /// as written.
    static func sentences(of text: String, withoutStating numbers: [StatedNumber]) -> String {
        let flagged = Set(numbers.map(\.text))
        return replySentences(text).filter { sentence in
            !statedNumbers(in: sentence).contains { flagged.contains($0.text) }
        }.joined()
    }

    /// The numbers the reply states, less those in a clause that states a
    /// general norm and those a clause advises after its advice word. A
    /// sentence with neither marker is read whole; one with a marker is read
    /// clause by clause, so "Your RMSSD averaged 62 ms this week, so I
    /// recommend an easy day" still states 62.
    static func statedNumbersAboutTheUser(in reply: String) -> [StatedNumber] {
        replySentences(DigitFolding.folded(reply)).flatMap { sentence -> [StatedNumber] in
            guard hasAGeneralNormMarker(sentence) || adviceStart(in: sentence) != nil else { return statedNumbers(in: sentence) }
            return replyClauses(sentence).flatMap(numbersAboutTheUser(inClause:))
        }
    }

    /// One clause's numbers about the user. A clause on the user's own data
    /// keeps all of them; a norm about people in general keeps none; advice
    /// keeps the numbers before its advice word: in "With RMSSD at 25 ms I
    /// recommend 8 hours" the 25 is the user's and the 8 is the advice.
    private static func numbersAboutTheUser(inClause clause: String) -> [StatedNumber] {
        guard !addressesTheUsersData(clause) else { return statedNumbers(in: clause) }
        if hasAGeneralNormMarker(clause) { return [] }
        guard let advice = adviceStart(in: clause) else { return statedNumbers(in: clause) }
        return statedNumbers(in: String(clause[..<advice]))
    }

    /// Phrases of a sentence about people in general, not the user's data:
    /// "adults typically need 7 to 9 hours", "studies put RMSSD at 20 to 70 ms".
    private static let generalNormMarkers = [
        "adults", "most people", "typically", "on average people", "research", "studies", "study", "guideline",
        "normal range", "for most", "in general", "population", "people your age", "healthy range"
    ]

    /// Advice: what the numbers after it are, not what the numbers before it
    /// are ("the recommended 150 minutes", "aim for 8 hours").
    private static let adviceMarker = #"\b(?:recommend(?:s|ed|ation)?|aim\s+for)\b"#

    /// Where the first advice word of `text` starts, or nil.
    private static func adviceStart(in text: String) -> String.Index? {
        text.range(of: adviceMarker, options: [.regularExpression, .caseInsensitive])?.lowerBound
    }

    /// Words that put a clause on the user's own data: "your RMSSD", "yours",
    /// "you slept", "you've averaged", "you're at", "you typically sit", "for
    /// you", "last night", "this week". "Your age" is a norm's population, not
    /// data. Advice to the user in the present tense ("we recommend you get
    /// 150 minutes", "if you sleep under 6 hours") is a norm. Flo's own "I" and
    /// "my" are advice.
    private static let usersDataMarker =
        #"\byours?\b(?!\s+age\b)|\byou(?:['’]ve)?\s+(?:\w+ed|slept|ran|rode|swam|had|got|hit|did|took|spent|went|kept|burnt)\b|"#
            + #"\byou(?:['’]re|\s+are)\b|\byou\s+(?:usually|typically|normally|tend\s+to|sit|average|run|hover)\b|\bfor\s+you\b|"#
            + #"\b(?:this\s+(?:week|morning)|last\s+(?:night|week)|today|yesterday)\b"#

    /// Where one clause of a sentence ends and the next begins: a semicolon,
    /// an em dash, or a comma before a joining word ("62 ms, so I recommend").
    /// A bare "and" or "to" is not a break: "7 and 9 hours" is one range.
    private static let clauseBreak =
        #";|—|,\s*(?=(?:so|but|and|while|whereas|though|although|yet|because|which)\b)"#

    /// A clause about people in general: it has a norm marker and does not
    /// address the user's own data.
    static func statesAGeneralNorm(_ clause: String) -> Bool {
        hasAGeneralNormMarker(clause) && !addressesTheUsersData(clause)
    }

    /// Whether `clause` puts a number on the user's own data
    /// (`usersDataMarker`). With the pattern missing it does, so every
    /// number in it is checked.
    private static func addressesTheUsersData(_ clause: String) -> Bool {
        guard let regex = DebugLogger.compiledPattern(usersDataMarker, options: [.caseInsensitive]) else { return true }
        return regex.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)) != nil
    }

    private static func hasAGeneralNormMarker(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return generalNormMarkers.contains { lowered.contains($0) }
    }

    /// The clauses of `sentence`, each with the break that opens it, so
    /// joining them rebuilds the sentence.
    static func replyClauses(_ sentence: String) -> [String] {
        guard let regex = DebugLogger.compiledPattern(clauseBreak, options: [.caseInsensitive]) else { return [sentence] }
        let ns = sentence as NSString
        var clauses: [String] = []
        var start = 0
        for match in regex.matches(in: sentence, range: NSRange(location: 0, length: ns.length)) where match.range.location > start {
            clauses.append(ns.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location
        }
        clauses.append(ns.substring(from: start))
        return clauses
    }

    // MARK: - Sources

    /// Every number in the sources, each pace written in them ("9:07 /mi"
    /// as 547 seconds), and how many items each JSON list in them holds, so
    /// "26 nights" grounds on a list of 26 nights. Sums and means of a list
    /// are not added: the app computes those.
    static func groundingSourceValues(_ sources: [String]) -> [Double] {
        var values: [Double] = []
        for source in sources {
            values += numbersInText(source) + groundingChangeSizes(in: source) + statedNumbers(inPacesOf: source) + groundingListCounts(inJSON: source)
        }
        return values
    }

    /// The size of each drop a tool returned: a `"change":-46` is said as
    /// "46 minutes earlier", a `"percent_change":-4.5` as "4.5% lower". Only
    /// the fields that hold a change: "-17.2" of anything else is not 17.2.
    private static func groundingChangeSizes(in source: String) -> [Double] {
        source.matches(of: #/"(?:change|difference|percent_change|slope_per_day|slope_per_week)"\s*:\s*-(\d+(?:\.\d+)?)/#).compactMap { Double($0.output.1) }
    }

    static func groundingListCounts(inJSON text: String) -> [Double] {
        guard let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[", let data = text.data(using: .utf8),
              let object = attempt("ReplyNumberGrounding.listCounts", { try JSONSerialization.jsonObject(with: data) }) else { return [] }
        return groundingListCounts(of: object)
    }

    private static func groundingListCounts(of object: Any) -> [Double] {
        switch object {
        case let list as [Any]: [Double(list.count)] + list.flatMap(groundingListCounts(of:))
        case let record as [String: Any]: record.values.flatMap(groundingListCounts(of:))
        default: []
        }
    }

    /// A value in a source, not a piece of a clock time or a date: "12:44"
    /// and an ISO date give no numbers, `"rmssd_ms":32.04` gives 32.04.
    private static let plainNumber = #"(?<![\d.])(?<!\d:)(?<!\d-)-?\d+(?:\.\d+)?(?![\d]|\.\d|:\d|-\d)"#

    static func numbersInText(_ text: String) -> [Double] {
        let text = DigitFolding.folded(text)
        guard let regex = DebugLogger.compiledPattern(plainNumber) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).flatMap { Double(text[$0]) }
        }
    }

    // MARK: - Matching

    /// Factors from a stored value into the unit the reply wrote: miles from
    /// metres or kilometres, kilometres from metres, feet from metres, hours
    /// from minutes or seconds, minutes from seconds or hours, a percent from
    /// a ratio. Any other unit, or none, takes the value as stored.
    static func storedValueFactors(forUnit unit: String) -> [Double] {
        switch unit {
        case "mi", "mile", "miles": [1, 1 / UnitConstants.metersPerMile, 1_000 / UnitConstants.metersPerMile]
        case "km", "kilometer", "kilometers", "kilometre", "kilometres": [1, 1 / 1000]
        case "ft", "feet", "foot": [1, 1 / 0.3048]
        case "h", "hr", "hrs", "hour", "hours": [1, 1 / 60, 1 / 3600]
        case "min", "mins", "minute", "minutes": [1, 1 / 60, 60]
        case "%", "percent": [1, 100]
        case "/mi": [1, UnitConstants.metersPerMile / 1_000]
        default: [1]
        }
    }

    static func isGrounded(_ number: StatedNumber, by values: [Double]) -> Bool {
        let candidates = [number.value] + number.alternates
        return values.contains { source in candidates.contains { convertsTo($0, from: source, unit: number.unit, within: number.halfStep) } }
    }

    /// Whether `source`, converted into `unit`, rounds to `stated`. A
    /// Fahrenheit temperature may come from Celsius.
    private static func convertsTo(_ stated: Double, from source: Double, unit: String, within halfStep: Double) -> Bool {
        let fahrenheit = unit.hasPrefix("°f") || unit == "°" || unit.hasPrefix("degree") || unit == "f"
        let conversions = storedValueFactors(forUnit: unit).map { source * $0 } + (fahrenheit ? [source * 9 / 5 + 32] : [])
        return conversions.contains { abs($0 - stated) <= halfStep + 1e-9 }
    }

    /// The difference or percent change of two grounded numbers, signed
    /// either way ("8 bpm", "-23%") or as a size ("23% lower").
    static func isDerived(_ number: StatedNumber, from grounded: [StatedNumber]) -> Bool {
        let values = grounded.map(\.value)
        let pairs = values.flatMap { a in values.filter { $0 != a }.map { (a, $0) } }
        let derived = pairs.flatMap { a, b in
            let change = b == 0 ? Double.nan : (a - b) / abs(b) * 100
            return [a - b, change, abs(change)]
        }
        return derived.contains { abs($0 - number.value) <= number.halfStep + 1e-9 }
    }

    /// Sentences with their trailing punctuation and space, so joining them
    /// rebuilds the text. A decimal point is not a sentence end, nor is the
    /// period of a month abbreviation ("Sept. 23") or of "kl." ("kl. 23"). "。", "！" and "？" end a
    /// sentence with no space after them.
    static func replySentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        var previous: Character = " "
        for character in text {
            let spaced = (previous == "." || previous == "!" || previous == "?" || previous == "\n") && (character == " " || character == "\n")
            let ends = (spaced && !endsWithAnAbbreviation(current)) || "。！？".contains(previous)
            if ends, !current.isEmpty {
                sentences.append(current)
                current = ""
            }
            current.append(character)
            previous = character
        }
        if !current.isEmpty { sentences.append(current) }
        return sentences
    }

    /// Whether `text` ends with a month's abbreviation and its period, or
    /// with the "kl." of a Danish or Norwegian clock time ("kl. 23").
    private static func endsWithAnAbbreviation(_ text: String) -> Bool {
        text.range(of: #"\b(?i:jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|kl)\.$"#, options: .regularExpression) != nil
    }
}
