import Foundation

// Which time the user's turn asks about. The app-state checks compare a claim
// with the current value: today's training load, today's overnight and last
// night's sleep. A reply to "How did I sleep on Monday?" that says "you slept
// 6 hours" without naming Monday is about Monday, and correcting it to last
// night's value would show, speak and save a false number. So on a turn about
// another time only the claims the reply itself places at now ("your TSB
// today is -30", a "## Today" heading) are checked; on a turn about now a
// claim's own sentence and the structure around it still place each claim.
// The user may ask in any of the app's languages
// (`MetricsVerifier+TurnWords.swift`).
extension MetricsVerifier {
    /// What time a question names, if any.
    enum NamedTime: Equatable {
        case now
        case another
    }

    /// Whether the user's turn asks about another time than now.
    /// `questions` are the user's messages, newest first. The newest decides
    /// when it names a time. A message that names now ("last night", "today")
    /// is about now even when it also names another time; the sentence-level
    /// checks place each claim then. A follow-up that names no time ("and the
    /// efficiency?") is about the time the message before it named; any other
    /// message that names none ("What's my TSB?") is about now.
    static func turnAsksAboutAnotherTime(_ questions: [String]) -> Bool {
        guard let newest = questions.first else { return false }
        if let named = namedTime(in: newest) { return named == .another }
        guard isAFollowUp(newest), let earlier = questions.dropFirst().first else { return false }
        return namedTime(in: earlier) == .another
    }

    /// The time `question` names: now before another, so "last night
    /// compared to Monday" is about now.
    static func namedTime(in question: String) -> NamedTime? {
        if namesTime(nowInQuestion, in: question) || namesTime(TurnWords.now, in: question) { return .now }
        if namesTime(anotherTimeInQuestion, in: question) || namesTime(TurnWords.another, in: question) { return .another }
        return nil
    }

    /// Whether `question` opens with a word that carries the question before
    /// it on ("and", "what about", "und", "et", "それと"...).
    static func isAFollowUp(_ question: String) -> Bool {
        let text = question.lowercased().drop { !$0.isLetter }
        if TurnWords.followUpOpenersUnbounded.contains(where: { text.hasPrefix($0) }) { return true }
        return TurnWords.followUpOpeners.contains { opener in
            text.hasPrefix(opener) && !(text.dropFirst(opener.count).first?.isLetter ?? false)
        }
    }

    /// The user's messages before the reply at `replyIndex` in `turns`,
    /// newest first, at most the two `turnAsksAboutAnotherTime` reads.
    static func questions(answeredBy replyIndex: Int, in turns: [ChatTurn]) -> [String] {
        guard turns.indices.contains(replyIndex) else { return [] }
        return Array(turns[..<replyIndex].reversed().filter { $0.role == .user }.prefix(2).map(\.text))
    }

    private static func namesTime(_ pattern: String, in question: String) -> Bool {
        guard let regex = DebugLogger.compiledPattern(pattern, options: [.caseInsensitive]) else { return false }
        return regex.firstMatch(in: question, range: NSRange(location: 0, length: (question as NSString).length)) != nil
    }

    /// Now, as an English question names it. "The night before last night"
    /// is another night, so "last night" after "before" is not now.
    private static let nowInQuestion =
        #"(?<!before\s)\blast\s+night\b|\b(?:tonight|today|this\s+morning|right\s+now|current(?:ly)?)\b"#

    /// Another time than now, as an English question names it: a past day, a
    /// span of days, a date or weekday, or a summary over many nights.
    /// Weekdays are matched whole: "sat" and "sun" are words of their own. A
    /// numeric date has a year, or follows "on": "7-9 hours" is a range and
    /// "4/5" a score.
    private static let anotherTimeInQuestion = "\\b(?:" + [
        #"yesterday|ago|night\s+before|before\s+last|other\s+night|that\s+night|nights|weekends?"#,
        #"last\s+(?:week|month|year|time)|(?:this|that|past|previous|prior)\s+(?:week|month|year)s?|over\s+the\s+(?:last|past)|(?:last|past)\s+\d+"#,
        #"averag(?:e|ed|es|ing)|avg|typical(?:ly)?|usual(?:ly)?|normally|trends?"#,
        #"(?:mon|tues|wednes|thurs|fri|satur|sun)days?"#,
        #"(?:january|february|march|april|june|july|august|september|october|november|december)"#,
        #"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)\.?\s+\d{1,2}(?:st|nd|rd|th)?"#,
        #"\d{1,2}(?:st|nd|rd|th)?\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*"#,
        #"\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[/.]\d{1,2}[/.]\d{2,4}|on\s+\d{1,2}/\d{1,2}|(?:on\s+)?the\s+\d{1,2}(?:st|nd|rd|th)"#
    ].joined(separator: "|") + ")\\b"
}

extension MetricsVerifier.AppState {
    /// This state for the reply at `replyIndex` of `turns`: with the user's
    /// messages it answers (`MetricsVerifier.questions(answeredBy:in:)`), so
    /// on a turn about another time the app-state checks read only the claims
    /// the reply places at now. No index, no messages.
    func answering(replyAt replyIndex: Int?, in turns: [ChatTurn]) -> MetricsVerifier.AppState {
        var state = self
        state.questions = replyIndex.map { MetricsVerifier.questions(answeredBy: $0, in: turns) } ?? []
        return state
    }
}
