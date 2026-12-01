import Foundation

// The words a question in each of the app's languages names a time with, for
// `MetricsVerifier.namedTime(in:)`. English is read by the patterns in
// `MetricsVerifier+Turn.swift`; these add the other languages. Weekday and
// month names come from Foundation's calendar symbols for each language, so
// every name the app's own dates use is read; the relative words ("gestern",
// "la semaine dernière", "昨日") are listed here. A fragment's space stands
// for any run of white space.
extension MetricsVerifier {
    enum TurnWords {
        /// The app's languages (`AppLanguage`), by catalogue code.
        static let appLanguages = [
            "en", "da", "de", "es", "fi", "fr", "is", "it", "ja", "ko", "nb", "nl", "pt-BR", "ru", "sv", "zh-Hans", "ar"
        ]

        /// Languages that write without spaces between words: their words
        /// are found anywhere in the question.
        private static let unspacedLanguages: Set<String> = ["ja", "ko", "zh-Hans"]

        /// Languages whose day and month names take endings ("i måndags",
        /// "tiistaina", "в прошлую среду", "á mánudaginn"): a name is read as
        /// the start of a word there. A stem that also starts another word
        /// ("сред" in "средний") only reads that question as another time,
        /// which skips the checks; it never rewrites a number.
        private static let inflectedLanguages: Set<String> = ["da", "nb", "sv", "fi", "is", "ru"]

        /// Now, in the other languages: last night, tonight, today, this
        /// morning. A false "now" lets the checks rewrite a number about
        /// another time, so a word that also means something else is left
        /// out: Arabic "اليوم" is also "per day".
        static let now = TurnWords.bounded([
            "letzte nacht", "vergangene nacht", "diese nacht", "gestern abend", "gestern nacht", "heute",
            "cette nuit", "la nuit dernière", "la nuit passée", "hier soir", "aujourd['’]hui", "ce matin",
            "anoche", "ayer por la noche", "la noche pasada", "hoy", "esta mañana", "esta noche",
            "ontem à noite", "ontem a noite", "noite passada", "hoje", "esta manhã",
            "stanotte", "questa notte", "ieri notte", "ieri sera", "la notte scorsa", "oggi", "stamattina", "stamani", "questa mattina",
            "vannacht", "afgelopen nacht", "vorige nacht", "gisternacht", "gisteravond", "vandaag", "vanochtend", "vanmorgen",
            "i nat", "i aftes", "i går aftes", "sidste nat", "i går kveld", "i kveld", "i natt", "inatt", "i går kväll", "igår kväll",
            "i kväll", "i dag", "idag", "i morges", "i morse",
            "viime yönä", "eilen illalla", "tänä yönä", "tänään", "tänä aamuna",
            "í nótt", "í gærkvöldi", "í gærkveldi", "í dag", "í morgun",
            "прошлой ночью", "этой ночью", "вчера ночью", "вчера вечером", "сегодня",
            "الليلة الماضية", "ليلة أمس", "ليلة البارحة", "مساء أمس", "هذا الصباح", "صباح اليوم"
        ]) + "|" + TurnWords.unbounded([
            "昨夜", "昨晩", "夕べ", "昨日の夜", "ゆうべ", "今日", "今朝", "今夜",
            "昨晚", "昨夜", "昨天晚上", "今天", "今早", "今晚", "어젯밤", "어제 밤", "간밤", "지난밤", "지난 밤", "오늘"
        ])

        /// Another time, in the other languages: a past day, a span of days,
        /// an average, or a weekday or month name. A word here that also means
        /// something else ("hier" is "here" in German, "media" is "social
        /// media") only skips the checks for that turn, so it is kept.
        static let another = TurnWords.bounded([
            "gestern", "vorgestern", "vorletzte nacht", "letzte[nr]? woche", "letzten monat", "vor \\d+ (?:tagen|nächten|wochen)",
            "diese woche", "diesen monat", "durchschnitt\\p{L}*",
            "hier", "avant[- ]hier", "la semaine dernière", "le mois dernier", "il y a \\d+", "cette semaine", "ce mois", "moyenne",
            "ayer", "anteayer", "antes de ayer", "la semana pasada", "el mes pasado", "hace \\d+", "esta semana", "este mes", "promedio",
            "ontem", "anteontem", "semana passada", "mês passado", "há \\d+", "este mês", "média", "media",
            "ieri", "l['’]altro ieri", "altroieri", "settimana scorsa", "mese scorso", "\\d+ giorni fa", "questa settimana", "questo mese", "mediamente",
            "gisteren", "eergisteren", "vorige week", "vorige maand", "\\d+ dagen geleden", "deze week", "deze maand", "gemiddeld\\p{L}*",
            "i går", "igår", "i forgårs", "i förrgår", "sidste uge", "sidste måned", "forrige uke", "forrige måned", "förra veckan",
            "förra månaden", "for \\d+ dage siden", "for \\d+ dager siden", "för \\d+ dagar sedan", "gennemsnit\\p{L}*",
            "gjennomsnitt\\p{L}*", "genomsnitt\\p{L}*",
            "eilen", "toissapäivänä", "viime viikolla", "viime kuussa", "\\d+ päivää sitten", "tällä viikolla", "keskimäärin", "keskiarvo\\p{L}*",
            "í gær", "í fyrradag", "í síðustu viku", "í síðasta mánuði", "fyrir \\d+ dögum", "meðaltal\\p{L}*",
            "вчера", "позавчера", "на прошлой неделе", "в прошлом месяце", "\\d+ (?:дн\\p{L}*|ноч\\p{L}*|недел\\p{L}*) назад",
            "на этой неделе", "в этом месяце", "в среднем",
            "в понедельник", "во вторник", "в среду", "в четверг", "в пятницу", "в субботу", "в воскресенье",
            "в январе", "в феврале", "в марте", "в апреле", "в мае", "в июне", "в июле", "в августе", "в сентябре",
            "в октябре", "в ноябре", "в декабре",
            "أمس", "الأمس", "أول أمس", "الأسبوع الماضي", "الشهر الماضي", "منذ \\d+", "هذا الأسبوع", "هذا الشهر", "متوسط", "المتوسط"
        ]) + "|" + TurnWords.unbounded([
            "昨日", "一昨日", "おととい", "先週", "先月", "日前", "週間前", "今週", "今月", "平均",
            "昨天", "前天", "上周", "上星期", "上个月", "天前", "本周", "这周", "这个月",
            "어제", "그저께", "그제", "지난주", "지난 주", "지난달", "지난 달", "일 전", "이번 주", "이번 달", "평균"
        ]) + "|" + TurnWords.calendarNames

        /// Words that open a follow-up carrying the question before it on.
        static let followUpOpeners = [
            "and", "what about", "how about", "also", "same for", "und", "was ist mit", "wie ist es mit", "wie sieht es mit", "auch",
            "et", "qu'en est-il", "qu’en est-il", "aussi", "y", "qué tal", "también", "e", "e quanto", "que tal", "também",
            "che mi dici", "anche", "en", "wat dacht je van", "hoe zit het met", "ook", "og", "hvad med", "hva med", "også",
            "och", "hur är det med", "vad sägs om", "också", "entä", "ja", "myös", "hvað með", "а", "и", "как насчёт", "как насчет",
            "тоже", "وماذا", "و ماذا", "ماذا عن"
        ]

        /// `followUpOpeners` in the languages written without spaces.
        static let followUpOpenersUnbounded = [
            "それで", "それと", "じゃあ", "では", "あと", "それから", "那么", "那", "还有", "另外", "그럼", "그리고", "그러면", "또"
        ]

        /// Every weekday and month name of every app language, from the
        /// calendar's own symbols. English "may" is left out: it is the verb.
        static let calendarNames: String = {
            let names = TurnWords.appLanguages.flatMap { language in
                TurnWords.symbols(language).filter { $0 != "may" }.map { (language: language, name: $0) }
            }
            let spacedNames = names.filter { !TurnWords.unspacedLanguages.contains($0.language) }
            let starts = spacedNames.compactMap { TurnWords.inflectedStem($0.name, language: $0.language) }
            let whole = spacedNames.filter { TurnWords.inflectedStem($0.name, language: $0.language) == nil }.map { $0.name }
            let anywhere = names.filter { TurnWords.unspacedLanguages.contains($0.language) }.map { $0.name }
            return [TurnWords.bounded(TurnWords.escaped(whole)), TurnWords.startsOfWords(TurnWords.escaped(starts)), TurnWords.unbounded(TurnWords.escaped(anywhere))].joined(separator: "|")
        }()

        private static func symbols(_ language: String) -> [String] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: language)
            let names = calendar.weekdaySymbols + calendar.standaloneWeekdaySymbols + calendar.monthSymbols + calendar.standaloneMonthSymbols
            let short = language == "zh-Hans" ? calendar.shortStandaloneWeekdaySymbols : []
            return (names + short).map { $0.lowercased() }
        }

        /// The part of `name` a word starting with it is read by, in a
        /// language whose names take endings: Russian drops its last letter
        /// ("сред" for "среда"), Icelandic its "-ur" ("mánudag"). Nil, for a
        /// name read only whole, when the language is not inflected or the
        /// stem would be short enough to start other words ("juni", "мар").
        private static func inflectedStem(_ name: String, language: String) -> String? {
            guard inflectedLanguages.contains(language) else { return nil }
            var stem = name
            if language == "ru" { stem = String(name.dropLast()) }
            if language == "is", name.hasSuffix("ur") { stem = String(name.dropLast(2)) }
            return stem.count >= (language == "ru" ? 4 : 5) ? stem : nil
        }

        /// Each name once, as a pattern for its own text; a space in a name
        /// stands for any run of white space.
        private static func escaped(_ names: [String]) -> [String] {
            Set(names).sorted().map { name in
                name.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: " ")
            }
        }

        /// Fragments read as whole words.
        private static func bounded(_ fragments: [String]) -> String {
            "(?<!\\p{L})(?:" + spaced(fragments) + ")(?!\\p{L})"
        }

        /// Fragments read as the start of a word.
        private static func startsOfWords(_ fragments: [String]) -> String {
            "(?<!\\p{L})(?:" + spaced(fragments) + ")\\p{L}*"
        }

        /// Fragments read anywhere.
        private static func unbounded(_ fragments: [String]) -> String {
            "(?:" + spaced(fragments) + ")"
        }

        /// The fragments as one alternation; none never matches.
        private static func spaced(_ fragments: [String]) -> String {
            guard !fragments.isEmpty else { return "(?!)" }
            return fragments.map { $0.replacingOccurrences(of: " ", with: "\\s+") }.joined(separator: "|")
        }
    }
}
