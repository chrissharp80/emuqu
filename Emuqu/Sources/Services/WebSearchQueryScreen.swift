import Foundation

/// The check every web-search query passes before Emuqu sends it to Tavily
/// or to Anthropic's search, whichever assistant wrote it.
///
/// Every model that can call `web_search` writes its query as free text, and
/// Tavily's terms (May 4, 2026) let it keep queries, use them to train AI
/// models and pass them to other search providers, and bar health
/// information from them; the same screened query is all Anthropic gets on
/// the Claude route (`ClaudeWebSearchRelay`). A model could copy a value of the user's into the
/// query ("is 6h12m sleep with SpO2 93% bad", "HRV 45 ms normal"): an Apple
/// Health reading, which guidelines 5.1.2(vi) and 5.1.3(i) bar, or one Emuqu
/// measured. So a query is refused when it carries a figure, an age band or
/// a sex, and the model is told to search again with a general question and
/// to tell the user what was kept out.
///
/// Every value of the user's Emuqu holds is a figure, except the two Apple
/// Health characteristics it reads (`HealthKitAuthorization.optionalReadTypes`):
/// date of birth, which reaches a model as an age or a date, both figures,
/// or as an age band ("middle-aged"), and biological sex, matched by its
/// words, the third-person pronouns that say it ("is her resting heart rate
/// high") and the life stages only one sex goes through
/// (`WebSearchPersonalWords`).
///
/// A figure is any character Unicode gives a numeric value (digits in every
/// script, fractions, Han numerals), a number written as a word, ordinal,
/// decade or counting word ("dozen") in a language the query may be written
/// in, or a Roman numeral (`SpelledNumberWords`).
///
/// Words are read in the languages the app ships. A number, age or sex
/// written in words in another language is not recognized; its digits are. The few names whose spelling holds a digit and
/// that carry no value of the user's (`namesWithDigits`: SpO2, VO2max, DFA
/// α1, Polar H10) pass whole.
enum WebSearchQueryScreen {
    /// Why a query was kept back.
    enum Refusal: Error, Sendable, Equatable {
        /// It holds a digit, a numeric character or a number word.
        case figure
        /// It names an age band.
        case age
        /// It names a sex.
        case sex

        /// Greppable name for the log line; the query itself is never logged.
        var logLabel: String {
            switch self {
            case .figure: "figure"
            case .age: "age"
            case .sex: "sex"
            }
        }

        /// What the model is told in place of results: search again without
        /// it, and tell the user in the reply that their details were kept
        /// out, so a vaguer answer does not read as Flo not trying.
        var modelNote: String {
            let what = switch self {
            case .figure: "a figure (a digit, a number word or an ordinal)"
            case .age: "an age band"
            case .sex: "a sex"
            }
            return """
            web search refused: the query holds \(what), and Emuqu sends none of the user's figures, age or sex to the search \
            service. Search again with a general query that leaves out every number, date, age and sex (for example 'normal \
            blood oxygen during sleep'), then compare the results with the user's data yourself. In your reply, tell the user \
            in one short sentence that Emuqu kept their numbers, age and sex out of the web search, so the results are general
            """
        }
    }

    /// `query` as the search service may receive it, or why it may not be
    /// sent.
    static func screened(_ query: String) throws(Refusal) -> ScreenedWebQuery {
        if let refusal = refusal(for: query) { throw refusal }
        return ScreenedWebQuery(text: query)
    }

    /// Why `query` would carry a value of the user's: a figure first, then
    /// an age band, then a sex. Nil when it carries none.
    static func refusal(for query: String) -> Refusal? {
        let queryWords = words(of: query)
        if queryWords.contains(where: holdsNumericCharacter) { return .figure }
        let languages = SpelledNumberWords.languages(of: query)
        if queryWords.contains(where: { SpelledNumberWords.isNumberWord($0, in: languages) }) { return .figure }
        if WebSearchPersonalWords.age.matches(queryWords, in: languages) { return .age }
        if WebSearchPersonalWords.sex.matches(queryWords, in: languages) { return .sex }
        return nil
    }

    /// `text`'s words, lowercased and folded (`folded(_:)`): the runs of
    /// letters and numeric characters between everything else. A soft
    /// hyphen, which ICU puts inside spelled-out compounds, joins rather
    /// than splits when `removingSoftHyphens`.
    static func words(of text: String, removingSoftHyphens: Bool = false) -> [String] {
        let source = removingSoftHyphens ? text.replacingOccurrences(of: "\u{AD}", with: "") : text
        var words: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in source.lowercased().unicodeScalars {
            if isDroppedMark(scalar) { continue }
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                current.append(folded(scalar))
            } else if !current.isEmpty {
                words.append(String(current))
                current = String.UnicodeScalarView()
            }
        }
        if !current.isEmpty { words.append(String(current)) }
        return words
    }

    /// One spelling for letters written several ways, so one list entry
    /// matches them all: Arabic alef with hamza or madda as bare alef, ta
    /// marbuta as ha, alef maksura as ya; Russian ё as е.
    private static func folded(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        foldedLetters[scalar] ?? scalar
    }

    private static let foldedLetters: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{0623}": "\u{0627}", "\u{0625}": "\u{0627}", "\u{0622}": "\u{0627}", "\u{0671}": "\u{0627}",
        "\u{0629}": "\u{0647}", "\u{0649}": "\u{064A}", "\u{0451}": "\u{0435}"
    ]

    /// Arabic short-vowel marks and the tatweel, which Unicode counts as
    /// letters but which do not change the word.
    private static func isDroppedMark(_ scalar: Unicode.Scalar) -> Bool {
        (0x064B ... 0x0652).contains(scalar.value) || scalar.value == 0x0670 || scalar.value == 0x0640
    }

    /// Whether `word` holds a numeric character, outside a name in
    /// `namesWithDigits`.
    private static func holdsNumericCharacter(_ word: String) -> Bool {
        !namesWithDigits.contains(word) && word.unicodeScalars.contains { $0.properties.numericType != nil }
    }

    /// Names of measures and straps the app works with whose spelling holds a
    /// digit and that carry no value of the user's.
    static let namesWithDigits: Set<String> = [
        "spo2", "vo2", "vo2max", "alpha1", "α1", "h10", "h9", "oh1"
    ]
}

/// A web-search query that passed `WebSearchQueryScreen`: the only form
/// `WebSearchService` sends, so no query reaches Tavily or Anthropic's
/// search without the check.
struct ScreenedWebQuery: Sendable, Equatable {
    let text: String

    fileprivate init(text: String) {
        self.text = text
    }
}
