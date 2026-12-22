import Foundation

/// Words that say a person's sex or age band, in every language the app
/// ships, for `WebSearchQueryScreen`.
///
/// Each list is matched these ways, all by fixed rules on the query's
/// lowercased words (`WebSearchQueryScreen.words(of:)`, which also folds
/// Arabic letter variants and the Russian ё), so the same query always gets
/// the same answer:
/// - `words`, whole, in a query of any language.
/// - `wordsInLanguage`, whole, in the languages the query is likely written
///   in (`SpelledNumberWords.QueryLanguages.likely`): words that are
///   ordinary words or names elsewhere (Swedish "far", father, is English
///   "far"; Icelandic "kona", woman, is Kona, the Ironman race).
/// - `wordsInWrittenLanguage` and `fragmentsInWrittenLanguage`, only in
///   the languages the recognizer gives the query
///   (`SpelledNumberWords.QueryLanguages.written`), without the English
///   every query is also read in: words that are ordinary elsewhere
///   (English "her" is "here" in Danish and Norwegian, "he" is "I have" in
///   Spanish and "they" in Finnish, "man" is "one" in German and Swedish;
///   Japanese 彼 starts Chinese 彼此, each other).
/// - `stems`, the beginnings of a word's inflected forms ("женщин" for
///   женщина, женщин, женщинам; "pregnan" for pregnant and pregnancy), in
///   the languages the query is likely written in
///   (`SpelledNumberWords.QueryLanguages.likely`), so one language's stem
///   does not refuse another's ordinary word.
/// - `fragments`, anywhere in the query's words joined by single spaces,
///   in a query of any language: words of scripts that do not separate
///   words (男 and 女 alone in Chinese and Japanese), that attach particles
///   (Korean) or clitics (Arabic المرأة, والنساء), and phrases whose words
///   are ordinary alone ("mittleren alters").
///
/// NaturalLanguage's lemma scheme is not used: it has no lemmas for Arabic,
/// Danish, Finnish, Icelandic, Japanese, Korean, Norwegian or Chinese, and
/// where it has them it reads inflected numbers as other words (Russian
/// "сорока", of forty, as "сорока", magpie), so stems cover every language
/// one way.
enum WebSearchPersonalWords {
    /// A sex, or a life stage only one sex goes through.
    static let sex = PersonalWordList(
        words: sexWords, wordsInLanguage: sexWordsInLanguage, stems: sexStems, fragments: sexFragments,
        wordsInWrittenLanguage: sexWordsInWrittenLanguage, fragmentsInWrittenLanguage: sexPronounFragments
    )

    /// An age band: a decade of life, a stage of growing up or growing old.
    /// Ages written as numbers, ordinals and decades built on a number word
    /// ("forties", "vierziger", "сорокалетний") are figures
    /// (`SpelledNumberWords`).
    static let age = PersonalWordList(words: ageWords, wordsInLanguage: [:], stems: ageStems, fragments: ageFragments)
}

/// One kind of personal word, in every shipped language.
struct PersonalWordList: Sendable {
    /// Whole words, matched in a query of any language.
    let words: Set<String>
    /// Whole words per language key (`SpelledNumberWords.vocabularies`),
    /// matched in the languages the query is likely written in.
    let wordsInLanguage: [String: Set<String>]
    /// Word beginnings per language key (`SpelledNumberWords.vocabularies`),
    /// matched in the languages the query is likely written in.
    let stems: [String: [String]]
    /// Pieces matched anywhere in the query's words joined by spaces.
    let fragments: [String]
    /// Whole words per language key, matched in the languages the query is
    /// written in.
    var wordsInWrittenLanguage: [String: Set<String>] = [:]
    /// Pieces per language key, matched anywhere in the query's words
    /// joined by spaces, in the languages the query is written in.
    var fragmentsInWrittenLanguage: [String: [String]] = [:]

    /// Whether `queryWords`, lowercased and folded
    /// (`WebSearchQueryScreen.words(of:)`), hold one of these words.
    func matches(_ queryWords: [String], in languages: SpelledNumberWords.QueryLanguages) -> Bool {
        if queryWords.contains(where: words.contains) { return true }
        let likelyWords = languages.likely.flatMap { wordsInLanguage[$0] ?? [] }
        if queryWords.contains(where: { likelyWords.contains($0) }) { return true }
        let writtenWords = languages.written.flatMap { wordsInWrittenLanguage[$0] ?? [] }
        if queryWords.contains(where: { writtenWords.contains($0) }) { return true }
        let joined = " " + queryWords.joined(separator: " ") + " "
        if fragments.contains(where: { joined.contains($0) }) { return true }
        let writtenFragments = languages.written.flatMap { fragmentsInWrittenLanguage[$0] ?? [] }
        if writtenFragments.contains(where: { joined.contains($0) }) { return true }
        let likelyStems = languages.likely.flatMap { stems[$0] ?? [] }
        return queryWords.contains { word in likelyStems.contains { word.hasPrefix($0) } }
    }
}

// MARK: - Sex

extension WebSearchPersonalWords {
    static let sexWords: Set<String> = [
        // English
        "male", "males", "female", "females", "men", "mens", "woman", "women", "womens", "masculine", "feminine",
        "girl", "girls", "boy", "boys", "lady", "ladies", "gentleman", "gentlemen", "guy", "guys",
        "mother", "mothers", "mom", "moms", "mum", "mums", "father", "fathers", "dad", "dads", "wife", "husband",
        "pregnant", "pregnancy", "pregnancies", "menopause", "menopausal", "perimenopause", "perimenopausal",
        "postmenopausal", "premenopausal", "menstrual", "menstruation", "menstruating", "ovulation", "postpartum",
        "prenatal", "antenatal", "postnatal", "breastfeeding", "lactating", "prostate",
        "she", "hers", "herself", "him", "his", "himself",
        // Spanish
        "hombre", "hombres", "mujer", "mujeres", "masculino", "femenino", "niña", "niñas", "chica", "chicas", "chico",
        "chicos", "señora", "señoras", "embarazada", "embarazadas", "embarazo", "menopausia", "menstruación", "madre",
        "madres", "padre",
        // German
        "mann", "mannes", "männer", "männern", "frau", "frauen", "männlich", "weiblich", "mädchen", "jungs", "damen",
        "herren", "mutter", "mütter", "vater", "väter", "schwanger", "schwangere", "schwangerschaft", "wechseljahre",
        // French
        "homme", "hommes", "femme", "femmes", "masculin", "féminin", "fille", "filles", "garçon", "garçons", "dames",
        "enceinte", "enceintes", "grossesse", "ménopause", "mère", "mères", "père", "pères", "maman",
        // Italian
        "uomo", "uomini", "donna", "donne", "maschile", "femminile", "ragazza", "ragazze", "ragazzo", "ragazzi",
        "signora", "signore", "incinta", "gravidanza", "menopausa", "mestruazioni", "mamma",
        // Portuguese
        "homem", "homens", "mulher", "mulheres", "menina", "meninas", "menino", "meninos", "garota", "garotas", "moça",
        "moças", "rapaz", "rapazes", "senhora", "senhoras", "grávida", "grávidas", "gravidez", "menstruação", "mãe", "mães",
        // Dutch
        "vrouw", "vrouwen", "mannen", "meisje", "meisjes", "jongen", "jongens", "zwanger", "zwangerschap", "menopauze",
        "menstruatie", "moeder", "moeders", "vader", "vaders",
        // Swedish, Danish, Norwegian
        "kvinna", "kvinnor", "män", "flicka", "flickor", "tjej", "tjejer", "pojke", "pojkar", "kille", "killar",
        "kvinde", "kvinder", "mænd", "pige", "piger", "dreng", "drenge", "kvinne", "kvinner", "menn", "jente", "jenter",
        "gutt", "gravid", "graviditet", "klimakteriet", "overgangsalder", "overgangsalderen", "mødre", "mödrar",
        // Finnish
        "mies", "miehet", "nainen", "naiset", "tyttö", "tytöt", "poika", "pojat", "raskaana", "raskaus", "äiti", "äidit",
        // Icelandic
        "konur", "stúlka", "stúlkur", "strákur", "strákar", "ólétt", "óléttar",
        // Russian
        "мужчина", "мужчины", "женщина", "женщины", "мужской", "женский", "девушка", "девушки", "девочка", "девочки",
        "мальчик", "мальчики", "беременная", "беременность", "менопауза", "климакс"
    ]

    /// Words matched only in their own language's queries.
    static let sexWordsInLanguage: [String: Set<String>] = [
        "sv": ["karl", "karlar", "mor", "far"],
        "da": ["mor", "far"],
        "nb": ["mor", "far"],
        "is": ["karl", "karlar", "kona", "konan"]
    ]

    /// Beginnings of inflected and derived forms, in languages that inflect
    /// them.
    static let sexStems: [String: [String]] = [
        "en": ["pregnan", "menopaus", "perimenopaus", "postmenopaus", "premenopaus", "menstru", "ovulat", "breastfe", "prostat"],
        "es": ["mujer", "hombre", "femen", "mascul", "embaraz", "menopaus", "menstrua", "lactanc", "posparto"],
        "de": ["frau", "männ", "weibl", "mädch", "schwanger", "wechseljahr", "menopaus", "menstrua", "stillzeit"],
        "fr": ["femme", "fémin", "mascul", "enceint", "grossess", "ménopaus", "menstru", "maternité"],
        "it": ["donn", "uomin", "femmin", "maschil", "gravidan", "menopaus", "mestrua", "allatt"],
        "pt": ["mulher", "homen", "feminin", "masculin", "grávid", "menopaus", "menstrua", "amament"],
        "nl": ["vrouw", "mannelijk", "meisje", "zwanger", "menopauz", "menstrua", "borstvoed"],
        "sv": ["kvinn", "flick", "pojk", "tjej", "manlig", "gravid", "klimakteri", "menstrua", "mamma", "pappa"],
        "da": ["kvind", "pige", "dreng", "mandlig", "gravid", "overgangsalder", "menstrua", "mødre", "fædre"],
        "nb": ["kvinn", "jent", "gutt", "mannlig", "gravid", "overgangsalder", "menstrua", "mødre", "fedre"],
        "fi": ["nais", "mies", "miehe", "tyttö", "tytö", "tytt", "poika", "poja", "raskau", "vaihdevuo", "kuukautis", "äiti", "äidi"],
        "is": ["konu", "kven", "karlm", "karla", "körl", "stúlk", "strák", "dreng", "ólétt", "meðgang", "tíðahvörf", "tíðahvarf"],
        "ru": [
            "женщин", "мужчин", "женск", "мужск", "девушк", "девочк", "мальчик", "мальчиш", "беременн", "менопауз",
            "климакс", "менструа"
        ]
    ]

    /// Third-person pronouns that say the person's sex, and English "man",
    /// which is "one" in German, Swedish, Danish and Norwegian ("wie schläft
    /// man besser"), matched in the languages the query is written in.
    /// Pronouns are left out where the word is also a common one in its own
    /// language: French "il" (it, in "il fait"),
    /// "lui" and "ils"; German "sie" (they, you) and "ihr"; Dutch "zij",
    /// "ze" and "haar" (hair); Spanish "ellos" and Portuguese "eles", which
    /// also name a mixed group; Arabic هو and هي, the copula in "ما هو";
    /// Finnish "hän", which says no sex.
    static let sexWordsInWrittenLanguage: [String: Set<String>] = [
        "en": ["man", "he", "her"],
        "es": ["él", "ella", "ellas"],
        "pt": ["ele", "ela", "elas", "dele", "dela", "delas"],
        "it": ["lui", "lei"],
        "fr": ["elle", "elles"],
        "de": ["er", "ihn", "ihm"],
        "nl": ["hij", "hem"],
        "sv": ["han", "hon", "honom", "henne", "hennes", "hans"],
        "da": ["han", "hun", "ham", "hende", "hendes", "hans"],
        "nb": ["han", "hun", "ham", "henne", "hennes", "hans"],
        "is": ["hann", "hún", "honum", "hennar", "hans"],
        "ru": ["он", "она", "его", "ее", "ей", "ему", "нее", "ней", "нему"]
    ]

    /// Japanese 彼 (he), written without a space before the next word.
    /// Chinese 他 is left out: it also starts 其他 (other) and 他们 (they).
    static let sexPronounFragments: [String: [String]] = [
        "ja": ["彼"]
    ]

    /// Chinese and Japanese write 男 (man, male) and 女 (woman, female)
    /// inside longer words; Korean attaches particles to its nouns; Arabic
    /// attaches clitics (folded: أ إ آ as ا, ة as ه, ى as ي).
    static let sexFragments: [String] = [
        // Chinese and Japanese
        "男", "女", "她", "孕", "妊娠", "妊婦", "绝经", "閉経", "更年期", "月经", "月経", "经期", "妈妈", "母亲", "母親", "爸爸", "父亲", "父親",
        // Korean
        "남성", "여성", "남자", "여자", "그녀", "소녀", "소년", "임신", "임산부", "폐경", "갱년기", "월경", "엄마", "어머니", "아빠", "아버지",
        // Arabic
        "رجل", "رجال", "مراه", "نساء", "نسائ", "ذكور", "انثي", "اناث", "فتاه", "فتيات", "حامل", "حوامل", "الحيض", "الطمث",
        "سن الياس", "الدوره الشهريه"
    ]
}

// MARK: - Age

extension WebSearchPersonalWords {
    static let ageWords: Set<String> = [
        // English
        "teen", "teens", "teenage", "teenaged", "teenager", "teenagers", "adolescent", "adolescents", "adolescence",
        "child", "children", "kid", "kids", "youth", "elderly", "senior", "seniors", "geriatric", "midlife", "aged",
        "twenties", "thirties", "forties", "fifties", "sixties", "seventies", "eighties", "nineties",
        // Spanish, Portuguese, Italian, French
        "adolescente", "adolescentes", "adolescencia", "adolescência", "anciano", "ancianos", "anciana", "ancianas",
        "idoso", "idosos", "idosa", "idosas", "anziano", "anziani", "anziana", "anziane", "âgé", "âgés", "âgée", "âgées",
        "ados", "niño", "niños", "criança", "crianças", "bambino", "bambini", "enfant", "enfants",
        // German, Dutch
        "jugendliche", "jugendlicher", "jugendlichen", "kinder", "tiener", "tieners", "bejaarde", "bejaarden", "ouderen",
        // Swedish, Danish, Norwegian, Finnish, Icelandic
        "tonåring", "tonåringar", "äldre", "ældre", "eldre", "pensionist", "pensionär", "pensjonist", "middelaldrende",
        "medelålders", "teini", "teinit", "vanhus", "vanhukset", "unglingur", "unglingar", "miðaldra",
        // Russian
        "подросток", "подростки", "пожилой", "пожилые", "пенсионер", "пенсионеры"
    ]

    /// Beginnings of inflected and derived age-band words.
    static let ageStems: [String: [String]] = [
        "en": [
            "teenag", "adolescen", "twentysomething", "thirtysomething", "fortysomething", "fiftysomething",
            "quadragenar", "quinquagenar", "sexagenar", "septuagenar", "octogenar", "nonagenar", "centenarian"
        ],
        "es": ["adolescen", "ancian", "treintañ", "cuarentón", "cuarentona", "cincuentón", "cincuentona", "sexagenar", "septuagenar", "octogenar"],
        "pt": ["adolescen", "idos", "quarentão", "quarentona", "cinquentão", "cinquentona", "sexagenár", "septuagenár", "octogenár"],
        "it": ["adolescen", "anzian", "ventenn", "trentenn", "quarantenn", "cinquantenn", "sessantenn", "settantenn", "ottantenn", "novantenn"],
        "fr": ["adolescen", "âgé", "quadragénair", "quinquagénair", "sexagénair", "septuagénair", "octogénair", "nonagénair"],
        "de": ["jugendlich", "teenager", "senior"],
        "nl": ["tiener", "bejaard", "adolescen", "senior"],
        "sv": ["tonår", "pensionär", "medelålder"],
        "da": ["teenage", "pensionist", "middelald"],
        "nb": ["tenåring", "pensjonist", "middelald"],
        "fi": ["teini", "vanhu", "ikääntyn", "eläkeläi"],
        "is": ["ungling", "aldrað", "miðaldr"],
        "ru": ["подрост", "пожил", "пенсионер", "престарел"]
    ]

    /// Phrases and the scripts that do not separate words.
    static let ageFragments: [String] = [
        " middle aged ", " middle age ", " older adults ", " mittleren alters ", " personas mayores ", " adultos mayores ",
        " tercera edad ", " mediana edad ", " terceira idade ", " meia idade ", " terza età ", " mezza età ", " troisième âge ",
        " middelbare leeftijd ", " keski ikä", " eldri borgar", " средних лет ", " среднего возраста ", " среднем возрасте ",
        // Chinese, Japanese, Korean
        "中年", "老年", "青少年", "青春期", "老人", "高齢", "思春期", "年配", "シニア", "十代", "청소년", "중년", "노인", "고령", "사춘기", "십대",
        // Arabic
        "مراهق", "مسن", "كبار السن", "منتصف العمر", "الشيخوخه"
    ]
}
