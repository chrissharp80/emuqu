import Foundation

/// A question's time words put the way Microsoft's recognizer reads them.
enum RecordTimeWords {
    private static let months = "january|february|march|april|may|june|july|august|september|october|november|december"

    static func forRecognizer(_ question: String, now: Date, region: Locale.Region? = Locale.current.region) -> String {
        let weekday = Calendar(identifier: .gregorian).component(.weekday, from: now)
        let isWeekend = weekday == 1 || weekday == 7
        let rewrites = [
            // Filed under the morning it ended, which was yesterday.
            (#"\b(the )?night before last\b"#, "yesterday"),
            (#"\b(the )?night of .{1,20}? into "#, ""),
            (#"\b(than|vs|versus|to|and|with|against) the night before\b"#, "$1 yesterday"),
            (#"\b(\d+|two|three|four|five|six|seven|ten|few|couple|couple of) nights\b"#, "$1 days"),
            (#"\b(today|yesterday|\w+day)['’]?s\b(?<!\bdays)"#, "$1"),
            // In March people mean the February just gone, not the year before's.
            ("\\blast (\(months))\\b", "in $1"),
            // "Is my bedtime getting later in March" asks about the bedtime, not late March.
            (#"\b(getting|gotten|got|getting up|going to bed|went to bed|to sleep|asleep|waking up|woke up|wake up|shifting|moving|drifting)( any| much| a lot| a bit)? (later|earlier) (?=in|during|over|this|last)"#, "$1 "),
            // The recognizer takes the first full calendar week.
            ("\\b(in |during |over )?the first week (of|in) (\(months))\\b", "from $3 1 to $3 7"),
            (#"\b(lately|recently|these days)\b"#, "in the past 30 days"),
            (#"\b((over|this|the|my) )+weekend\b"#, isWeekend ? "this weekend" : "last weekend")
        ]
        let text = rewrites.reduce(question.lowercased()) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
        return withSeasons(text, now: now, isSouthern: region.map(southernRegions.contains) ?? false)
    }

    /// South of the equator the seasons fall half a year apart.
    private static let southernRegions: Set<Locale.Region> = [.australia, .newZealand, .southAfrica, .argentina, .chile, .uruguay, .paraguay, .brazil, .bolivia, .peru]
    private static let seasonStarts = [("winter", 12), ("spring", 3), ("summer", 6), ("fall", 9), ("autumn", 9)]

    /// "This winter" as its dates: the latest one that has begun, or for "last
    /// winter" while one is under way, the one before.
    private static func withSeasons(_ text: String, now: Date, isSouthern: Bool) -> String {
        seasonStarts.reduce(text) { text, season in
            guard let found = text.range(of: "\\b(this|last|over the|in the|the)( past)? \(season.0)\\b", options: .regularExpression),
                  let days = days(startingIn: isSouthern ? (season.1 + 5) % 12 + 1 : season.1, isLast: text[found].hasPrefix("last"), now: now) else { return text }
            return text.replacingCharacters(in: found, with: "from \(days.first) to \(days.last)")
        }
    }

    private static func days(startingIn month: Int, isLast: Bool, now: Date) -> RecordDays? {
        let calendar = Calendar.current
        let formatter = FactLocalDay.formatter()
        let year = calendar.component(.year, from: now)
        let starts = (0 ... 2).compactMap { calendar.date(from: DateComponents(year: year - $0, month: month, day: 1)) }.filter { $0 <= now }
        let spans = starts.compactMap { start in calendar.date(byAdding: DateComponents(month: 3, day: -1), to: start).map { (start, $0) } }
        guard let span = spans.first(where: { !isLast || $0.1 < now }) else { return nil }
        return RecordDays(first: formatter.string(from: span.0), last: formatter.string(from: min(span.1, now)))
    }
}
