import Foundation
import NaturalLanguage

/// Numbers written as words, in every language the app ships, read from the
/// spell-out rules ICU keeps for each locale (`NumberFormatter.spellOut`)
/// rather than from a word list, with the forms those rules do not write
/// added by language (`inflectedNumberWords`, `inflectedNumberStems`).
///
/// A language's number words are the words its spell-outs of 0 to 100, 200,
/// 1,000, 2,000, 1,000,000 and 2,000,000 start or end with: whole compounds
/// ("einundzwanzig", "kaksikymmentä", "vingt"), scale words ("hundred",
/// "mil", "сто") and units, never the joining words inside a spell-out
/// ("y", "og", "et", "e"). Soft hyphens ICU puts inside compounds are taken
/// out first.
///
/// Three exceptions:
/// - The words that spell one (the spell-out of 1, and the first word of
///   "one hundred", "one thousand", "one million") are left out: in most of
///   the shipped languages they are also the indefinite article ("un",
///   "ein", "en", "een", "um"), which nearly every query holds. A lone "one"
///   therefore passes; a digit 1 never does.
/// - Words of one character are left out: Korean's single-syllable
///   Sino-Korean digits (이, 사, 오, 구) are also everyday words. Two-syllable
///   ones (이십, 구십) count.
/// - Korean also counts in native numerals (여덟 시간, eight hours), a rule
///   set `NumberFormatter` cannot select, so they are added
///   (`koreanNativeNumerals`).
///
/// A word is a number word in a language when it is one of its number words
/// whole, or, in the languages the query is likely written in, when it
/// starts with one of at least `minimumStemLength` letters (two in Korean,
/// whose words carry their particles): compounds written as one word
/// ("fortyfive"), ordinals and decades built on the cardinal ("seventh",
/// "vierzigste", "quarantaine", "fyrtiotalet", "사십대"). Ordinals and
/// inflected forms that do not start with the cardinal ("fifth", "сорока",
/// "пятидесяти", "neljän", "fertugur") are listed by language. Arabic words
/// are read with and without an attached clitic ("والخمسين", and fifty), and
/// its tens in the oblique case ("خمسين") as well as the nominative ICU
/// writes ("خمسون").
///
/// Counting words that are not spell-outs ("dozen", Danish "snes", a
/// score, English "fourscore") are listed with the inflected forms; bare
/// "score" is not, since it is the app's own word for a recovery or sleep
/// score. Roman numerals count too (`isRomanNumeral`).
///
/// Japanese and Chinese spell numbers in Han numerals, which carry a numeric
/// value of their own (`Unicode.Scalar.Properties.numericType`) and are
/// caught as figures before any word is read.
///
/// Which languages a query is read in comes from `languages(of:)`: "to" is
/// two in Danish and Norwegian, "sex" six in Swedish, "due" two in Italian,
/// and none of them a number in an English query.
enum SpelledNumberWords {
    /// The languages a query's words are read in.
    struct QueryLanguages: Sendable, Equatable {
        /// The languages the recognizer gives the query: the likeliest and
        /// every other it gives at least `minimumLikelihood`. Words that are
        /// ordinary in another language are matched only here (English
        /// "her", Danish and Norwegian "here").
        let written: [String]
        /// The languages the query is likely written in, English always
        /// among them: words are matched here by their beginning too, whose
        /// stems would refuse ordinary words of other languages ("venti",
        /// twenty, starts "ventilation").
        let likely: [String]
        /// The languages whole words are matched in: `likely`, or every
        /// shipped language when the recognizer is not confident of any.
        let read: [String]
    }

    /// Whether `word`, lowercased and folded (`WebSearchQueryScreen.words(of:)`),
    /// spells a number: whole in one of `languages.read`, by its beginning
    /// in one of `languages.likely`, or as a Roman numeral (`isRomanNumeral`).
    static func isNumberWord(_ word: String, in languages: QueryLanguages) -> Bool {
        languages.read.contains { spellsNumberWhole(word, in: $0) }
            || languages.likely.contains { spellsNumberByBeginning(word, in: $0) }
            || isRomanNumeral(word, in: languages)
    }

    /// The shipped languages `query` may be written in. Likely: the one the
    /// on-device language recognizer gives most, every other it gives at
    /// least `minimumLikelihood`, and English, the language the tool asks
    /// queries in, which the recognizer misreads in short queries ("HRV
    /// fortyfive" as Danish). Read: those, or every shipped language when
    /// the most likely one is under `confidentLikelihood`, so a short or
    /// mixed query is read in all of them.
    static func languages(of query: String) -> QueryLanguages {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = vocabularies.keys.map { NLLanguage(rawValue: $0) }
        recognizer.processString(query)
        let hypotheses = recognizer.languageHypotheses(withMaximum: vocabularies.count).sorted { $0.value > $1.value }
        let detected = hypotheses.first.map { likeliest in
            [likeliest.key.rawValue] + hypotheses.dropFirst().filter { $0.value >= minimumLikelihood }.map(\.key.rawValue)
        } ?? []
        let likely = detected.contains(toolQueryLanguage) ? detected : detected + [toolQueryLanguage]
        let isConfident = (hypotheses.first?.value ?? 0) >= confidentLikelihood
        return QueryLanguages(written: detected, likely: likely, read: isConfident ? likely : Array(vocabularies.keys))
    }

    /// How likely another language must be for its words to count too:
    /// "søvn to timer" reads as Norwegian at 0.71 and Danish at 0.29,
    /// "dormir seis horas" as Spanish at 0.62 and Portuguese at 0.38, while
    /// an English query gives the others under 0.02.
    static let minimumLikelihood = 0.2

    /// Below this for its most likely language, a query's whole words are
    /// read in every shipped language. On macOS 27.2 a plain English
    /// question reads as English at 0.92 to 0.99, while short ones do not:
    /// "Polar H10 battery life" 0.61, "sleep apnea" 0.63, "Stryd firmware
    /// update" Danish 0.45.
    static let confidentLikelihood = 0.9

    /// The language `web_search` asks its queries in.
    static let toolQueryLanguage = "en"

    /// The fewest letters a number word must have for words starting with
    /// it to count ("forty" in "fortyfive"; "ten" would take "tenant").
    static let minimumStemLength = 5

    /// Each shipped language's number words, keyed by the identifier
    /// `NLLanguage` uses for it: the language code, with the script when the
    /// app's localization names one (`zh-Hans`). Arabic's tens are added in
    /// the oblique case.
    static let vocabularies: [String: Set<String>] = {
        let localizations = Bundle.main.localizations.filter { $0 != "Base" }
        var vocabularies: [String: Set<String>] = [:]
        for identifier in localizations {
            vocabularies[languageKey(identifier), default: []].formUnion(numberWords(in: Locale(identifier: identifier)))
        }
        vocabularies["ko", default: []].formUnion(koreanNativeNumerals)
        vocabularies["ar"] = vocabularies["ar"].map(withArabicObliqueTens)
        return vocabularies
    }()

    // MARK: - Matching

    private static func spellsNumberWhole(_ word: String, in language: String) -> Bool {
        readings(of: word, in: language).contains { reading in
            vocabularies[language]?.contains(reading) == true || inflectedNumberWords[language]?.contains(reading) == true
        }
    }

    private static func spellsNumberByBeginning(_ word: String, in language: String) -> Bool {
        let stems = numberStems[language] ?? []
        return readings(of: word, in: language).contains { reading in
            stems.contains { reading.hasPrefix($0) } || (numberInfixes[language] ?? []).contains { reading.contains($0) }
        }
    }

    /// `word` as it may be read in `language`: in Arabic also without one
    /// attached clitic ("و", and; "ال", the; "بال", with the), so long as
    /// two letters are left.
    private static func readings(of word: String, in language: String) -> [String] {
        guard language == "ar" else { return [word] }
        let stripped = arabicClitics.compactMap { clitic -> String? in
            guard word.hasPrefix(clitic), word.count - clitic.count >= 2 else { return nil }
            return String(word.dropFirst(clitic.count))
        }
        return [word] + stripped
    }

    /// Each language's word beginnings: its number words of at least
    /// `minimumStemLength` letters (every one in Korean), and the listed
    /// stems of forms that do not start with a cardinal.
    private static let numberStems: [String: [String]] = {
        var stems: [String: [String]] = [:]
        for (language, words) in vocabularies {
            let shortest = language == "ko" ? 2 : minimumStemLength
            let wholeOnly = wholeOnlyNumberWords[language] ?? []
            stems[language] = words.filter { $0.count >= shortest && !wholeOnly.contains($0) }.sorted() + (inflectedNumberStems[language] ?? [])
        }
        return stems
    }()

    // MARK: - ICU spell-outs

    /// The values whose spell-outs give a language's number words.
    private static let spelledValues: [Int] = Array(0 ... 100) + [200, 1_000, 2_000, 1_000_000, 2_000_000]

    /// The first and last words of each spell-out in `locale`, without the
    /// words that spell one and words of one character.
    private static func numberWords(in locale: Locale) -> Set<String> {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .spellOut
        let spelled = { (value: Int) in WebSearchQueryScreen.words(of: formatter.string(from: NSNumber(value: value)) ?? "", removingSoftHyphens: true) }
        let edges = spelledValues.map(spelled).flatMap { words in [words.first, words.last].compactMap { $0 } }
        let one = Set(spelled(1) + [100, 1_000, 1_000_000].compactMap { value in
            let words = spelled(value)
            return words.count > 1 ? words.first : nil
        })
        return Set(edges).subtracting(one).filter { $0.count > 1 }
    }

    /// A localization identifier as `NLLanguage` names it: "pt-BR" is "pt",
    /// "zh-Hans" stays "zh-Hans".
    private static func languageKey(_ identifier: String) -> String {
        let components = Locale.Components(identifier: identifier).languageComponents
        let code = components.languageCode?.identifier ?? identifier
        guard let script = components.script?.identifier else { return code }
        return "\(code)-\(script)"
    }

    /// Arabic's number words with each nominative ten ("خمسون") also in the
    /// oblique case ("خمسين"), the form after a preposition and in most
    /// written questions.
    private static func withArabicObliqueTens(_ words: Set<String>) -> Set<String> {
        words.union(words.filter { $0.hasSuffix("ون") }.map { String($0.dropLast(2)) + "ين" })
    }
}

// MARK: - Forms ICU's cardinal spell-outs do not write

extension SpelledNumberWords {
    /// Korean native numerals of two syllables or more (ICU's
    /// `%spellout-cardinal-native` rule set for "ko"): 1, 5 to 9, and the
    /// tens 20 to 90 but 50 (쉰, one syllable).
    static let koreanNativeNumerals: Set<String> = [
        "하나", "다섯", "여섯", "일곱", "여덟", "아홉", "스물", "스무", "서른", "마흔", "예순", "일흔", "여든", "아흔"
    ]

    /// Clitics Arabic attaches to the front of a word, longest first: "and
    /// the", "so the", "with the", "like the", "for the", "the", "and",
    /// "so", "with", "for", "like".
    static let arabicClitics = ["وال", "فال", "بال", "كال", "لل", "ال", "و", "ف", "ب", "ل", "ك"]

    /// Whole inflected forms, matched like the spell-outs: Russian cases
    /// whose stems also start ordinary words (семи, of seven, and семинар;
    /// трем, to three, and тремор),
    /// Icelandic genders and cases, Finnish genitives, the ordinals
    /// "nono"/"nona", and counting words: tens ("decena", "dezena",
    /// Icelandic "tugur"), dozens ("tylft", "دزينة", Korean 다스) and scores
    /// ("fourscore", Swedish "tjog", Danish and Norwegian "snes").
    static let inflectedNumberWords: [String: Set<String>] = [
        "ru": [
            "двух", "двум", "двумя", "трех", "трем", "тремя", "четырех", "четырем", "четырьмя", "пяти", "пятью", "шести",
            "шестью", "семи", "пятый", "пятая", "пятое", "пятого", "пятой", "пятом", "пятым", "шестой", "шестая",
            "шестое", "шестого", "шестом", "шестым", "третий", "третья", "третье", "третьего", "третьей", "третьем",
            "сотый", "сотни", "сотен"
        ],
        "is": [
            "tvo", "tvær", "tvö", "tveggja", "tveimur", "þrjá", "þrjú", "þriggja", "þremur", "fjóra", "fjögur", "fjögurra", "fjórum",
            "tylft", "tylftir", "tugur", "tugir", "tugi", "tuga", "tugum"
        ],
        "fi": ["kahden", "kolmen", "neljän", "viiden", "kuuden", "seitsemän", "yhdeksän", "sadan", "tuhannen"],
        "it": ["nono", "nona", "settimo", "settima", "settimi", "settime"],
        "pt": ["nono", "nona", "dezena", "dezenas"],
        "es": ["docena", "docenas", "decena", "decenas"],
        "en": ["twoscore", "fourscore", "sixscore"],
        "sv": ["tjog", "tjogtal"],
        "da": ["snes"],
        "nb": ["snes"],
        "ar": ["عشرات", "مئات", "الاف", "دزينه", "دزينات", "دسته"],
        "ko": ["다스"]
    ]

    /// Beginnings of ordinals, decades and inflected forms that do not start
    /// with a cardinal of `minimumStemLength` letters.
    static let inflectedNumberStems: [String: [String]] = [
        "en": [
            "third", "fourth", "fifth", "sixth", "ninth", "tenth", "twelfth", "dozen",
            "twentie", "thirtie", "fortie", "fiftie", "sixtie", "seventie", "eightie", "ninetie"
        ],
        "de": ["dritt", "viert", "fünft", "sechst", "siebt", "neunt", "zehnt", "elft", "zwölft", "dutzend"],
        "nl": ["derde", "vierde", "vijfde", "zesde", "zevende", "achtste", "negende", "tiende", "elfde", "twaalfde", "dozijn"],
        "sv": ["tredje", "fjärde", "femte", "sjätte", "sjunde", "åttonde", "nionde", "tionde", "elfte", "tolfte", "dussin"],
        "da": [
            "tredje", "fjerde", "femte", "sjette", "syvende", "ottende", "niende", "tiende", "ellevte", "tolvte", "tyvende",
            "tyverne", "trediverne", "tresserne", "firserne", "dusin", "snesevis"
        ],
        "nb": [
            "tredje", "fjerde", "femte", "sjette", "sjuende", "syvende", "åttende", "niende", "tiende", "ellevte", "tolvte", "tjuende",
            "tjueår", "dusin", "snesevis"
        ],
        "fr": [
            "quatrièm", "cinquièm", "sixièm", "septièm", "huitièm", "neuvièm", "dixièm", "onzièm", "douzièm", "treizièm",
            "quatorzièm", "quinzièm", "seizièm", "trentièm", "quarantièm", "cinquantièm", "soixantièm", "centièm", "millièm",
            "dizain", "douzain", "trentain", "quarantain", "cinquantain", "soixantain"
        ],
        "es": [
            "tercer", "quint", "sext", "séptim", "septim", "octav", "noven", "décim", "decim", "treint", "veint",
            "cuarent", "cincuent", "sesent", "setent", "ochent", "novent"
        ],
        "pt": ["terceir", "quint", "sext", "sétim", "setim", "oitav", "décim", "decim", "trint", "quarent", "cinquent", "sessent", "setent", "oitent", "novent", "dúzia"],
        "it": [
            "terz", "quart", "quint", "sest", "ottav", "decim", "undicesim", "dodicesim", "ventesim", "trentesim",
            "quarantesim", "cinquantesim", "centesim", "dozzin", "decin", "ventin"
        ],
        "fi": [
            "kolmas", "kolmann", "neljäs", "neljänn", "viides", "viidenn", "kuudes", "kuudenn", "seitsemäs", "seitsemänn",
            "kahdeksas", "kahdeksann", "yhdeksäs", "yhdeksänn", "sadas", "tuhannes", "tusin"
        ],
        "is": [
            "þriðj", "fjórð", "fimmt", "sjött", "sjöund", "áttund", "níund", "tíund", "tólft", "tuttugast",
            "tvítug", "þrítug", "fertug", "fimmtug", "sextug", "sjötug", "áttræð", "níræð"
        ],
        "ru": [
            "четверт", "седьм", "восьм", "девят", "десят", "одиннадцат", "двенадцат", "тринадцат", "четырнадцат",
            "пятнадцат", "шестнадцат", "семнадцат", "восемнадцат", "девятнадцат", "двадцат", "тридцат", "сорок",
            "пятидесят", "шестидесят", "семидесят", "восьмидесят", "девяност", "тысяч", "миллион", "дюжин"
        ],
        "ar": ["ثالث", "رابع", "خامس", "سادس", "سابع", "ثامن", "تاسع", "عاشر", "ستين"],
        "ko": ["셋째", "넷째", "열하나", "열둘", "열셋", "열넷", "열다섯", "열여섯", "열일곱", "열여덟", "열아홉"]
    ]

    /// Pieces that make a word a number wherever they stand in it: Finnish
    /// tens, written inside the compound ("neljäkymmentä", forty;
    /// "nelikymppinen", in one's forties), and Japanese counting words in
    /// kana, written without a space before the next word.
    static let numberInfixes: [String: [String]] = [
        "fi": ["kymmen", "kymppi", "kympin"],
        "ja": ["ふたつ", "みっつ", "よっつ", "いつつ", "むっつ", "ななつ", "やっつ", "ここのつ", "ダース"]
    ]

    /// Number words matched only whole, because ordinary words of their
    /// language start with them: Italian "venti" (twenty) starts
    /// "ventilazione" and "ventilatorio".
    static let wholeOnlyNumberWords: [String: Set<String>] = [
        "it": ["venti"]
    ]
}

// MARK: - Roman numerals

extension SpelledNumberWords {
    /// Whether `word` is a Roman numeral from 2 to 89 in its standard form
    /// ("ii", "xii", "xlv"), outside the words it also spells in a language
    /// the query is written in (`romanNumeralLookalikes`). A single letter is
    /// not read as one ("I", "V" in "Polar Vantage V", "X"), and neither is
    /// any numeral with C, D or M, whose short forms are units and
    /// abbreviations ("cm", "mm", "cc", "cd", "mi").
    static func isRomanNumeral(_ word: String, in languages: QueryLanguages) -> Bool {
        guard romanNumerals.contains(word) else { return false }
        return !languages.written.contains { romanNumeralLookalikes[$0]?.contains(word) == true }
    }

    /// The standard forms of 2 to 89 in I, V, X and L.
    static let romanNumerals: Set<String> = {
        let tens = ["", "x", "xx", "xxx", "xl", "l", "lx", "lxx", "lxxx"]
        let units = ["", "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix"]
        return Set(tens.flatMap { ten in units.map { ten + $0 } }.filter { $0.count >= 2 })
    }()

    /// Roman numerals that are ordinary words in a language: "vi" (we in
    /// Swedish, Danish and Norwegian; I saw in Spanish and Portuguese; there
    /// in Italian), "li" (them in Italian, I read in Portuguese) and "liv"
    /// (life in Swedish, Danish and Norwegian).
    static let romanNumeralLookalikes: [String: Set<String>] = [
        "es": ["vi"], "pt": ["vi", "li"], "it": ["vi", "li"], "sv": ["vi", "liv"], "da": ["vi", "liv"], "nb": ["vi", "liv"]
    ]
}
