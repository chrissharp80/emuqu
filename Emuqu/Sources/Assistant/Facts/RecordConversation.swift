import Foundation

/// A message the user can send with a tap, shown under a reply.
struct ReplySuggestion: Codable, Hashable, Sendable {
    let label: String
    let message: String
}

/// The app's reply to a message about the user's records.
struct RecordReply: Equatable, Sendable {
    let text: String
    var suggestions: [ReplySuggestion] = []
    /// One sentence a model may reword.
    var mayBeReworded = false
}

/// Answers English messages about the user's records, remembering the last
/// one so "and yesterday?" has something to follow. A message about the
/// records always gets a reply here, if only to say what wasn't clear: a
/// model asked to answer it without them makes one up.
@MainActor
final class RecordConversation {
    private struct Asked {
        let question: RecordQuestion
        let days: [RecordDays]
        let at: Date
        /// The user's message it answered (`ChatTurn.id`).
        let turnID: UUID?
    }

    private let sorter: QuestionSubjectModel
    private let times = RecordTimes()
    /// The questions answered in this chat, the latest last.
    private var topics: [Asked] = []
    /// The message being answered.
    private var asking: UUID?
    /// How long a follow-up can refer back.
    private static let memory: TimeInterval = 300

    init(sorter: QuestionSubjectModel) {
        self.sorter = sorter
    }

    /// `conversation` is the chat up to and including `message`. A
    /// question is forgotten once it isn't in the chat before this one (a new
    /// chat, or this one asked again), or another model has answered since:
    /// "and yesterday?" then follows that answer.
    ///
    /// During a workout only a question about a measure that can't mean the
    /// workout under way is answered (`outsideTheWorkout`).
    func reply(to message: String, in conversation: [ChatTurn], records: RecordAnswerer, duringWorkout: Bool = false) async -> RecordReply? {
        while let latest = topics.last, !Self.isTopic(latest, in: conversation) { topics.removeLast() }
        asking = conversation.last?.id
        guard QuestionSubjectModel.isEnglish(message.replacingOccurrences(of: "—", with: "-").replacingOccurrences(of: "α", with: "a")) else { return nil }
        if duringWorkout { return await outsideTheWorkout(message, records: records) }
        if let chip = PrefabQuestion.allCases.first(where: { $0.prompt == message }) {
            return await RecordInsights(records: records, context: records.context).answer(chip).map { RecordReply(text: $0) }
        }
        if let before = await nightBefore(message, records: records) { return before }
        // The sorter reads a bare "and yesterday?" as a question of its own.
        let now = records.registry.now()
        if recent(now) != nil, times.namesOnlyATime(message, now: now), let followUp = await followUp(message, times.reading(of: message, now: now), records: records) { return followUp }
        if let both = await twoParts(message, records: records) { return both }
        return await single(message, records: records)
    }

    private static func isTopic(_ topic: Asked, in conversation: [ChatTurn]) -> Bool {
        guard let asked = conversation.dropLast().lastIndex(where: { $0.id == topic.turnID }) else { return false }
        return conversation[asked...].allSatisfy { $0.role == .user || $0.providerID == nil || $0.providerID == .apple }
    }

    /// A question asked during a workout about what can't mean it ("my
    /// recovery", "my HRV last night"), answered as any other; nil for the
    /// rest ("my pace", "how am I doing", "my HRV right now"), which the
    /// model answers with the live numbers.
    private func outsideTheWorkout(_ message: String, records: RecordAnswerer) async -> RecordReply? {
        guard !message.lowercased().contains(Self.rightNow),
              case let .asks(question) = await sorter.sorting(of: message), !question.measure.mayMeanThisWorkout else { return nil }
        return await single(message, records: records)
    }

    /// Words that put a question in the workout under way.
    private static let rightNow = #/\b(right now|now|currently|at the moment|so far|this (run|ride|walk|hike|workout|session))\b/#

    private func single(_ message: String, records: RecordAnswerer) async -> RecordReply? {
        let now = records.registry.now()
        let reading = times.reading(of: message, now: now)
        switch await sorter.sorting(of: message) {
        case var .asks(question):
            question.words = message
            // "What time have I been waking up" asks for more than this morning.
            if question.work == .one, reading == .days([]), message.lowercased().contains(#/\b(have i|i have|i've|ive) (been|usually)\b/#) { question.work = .average }
            let when = question.measure == .heartRateAt || [.bedtime, .wakeTime].contains(question.measure) ? times.reading(of: RecordWords.withoutClock(message), now: now) : reading
            guard case let .days(named) = when else { return RecordReply(text: "I'm not sure which days you mean. Try a date, like March 3, or a stretch, like the past 7 days.") }
            var days = named.isEmpty && Self.followsOn(message) ? recent(now)?.days ?? [] : named
            if days.isEmpty, Self.asksOfAllTime(message, question) { days = [.all(to: records.today)] }
            return await answer(question, days: days, records: records)
        case let .either(first, second):
            return await offer(first, second, message, reading, records: records)
        case .unclear:
            return await followUp(message, reading, records: records) ?? RecordReply(text: "I'm not sure what you mean. Try asking for one thing, like your HRV last night or your runs this month.")
        case .notRecords:
            return await followUp(message, reading, records: records)
        }
    }

    /// "My longest nap ever", "the furthest I've run": every record, not the last month's.
    private static func asksOfAllTime(_ message: String, _ question: RecordQuestion) -> Bool {
        // Read one night at a time.
        guard ![.heartRateAt, .hrvDetail].contains(question.measure) else { return false }
        let text = message.lowercased().replacingOccurrences(of: "’", with: "'")
        switch question.work {
        case .highest, .lowest: return text.contains(#/\b(ever|all[- ]time|on record|i'?ve|have i|i have)\b/#)
        case .count, .total, .tagged: return text.contains(#/\b(ever|all[- ]time|in total since i started)\b/#)
        default: return false
        }
    }

    private func offer(_ first: RecordQuestion.Measure, _ second: RecordQuestion.Measure, _ message: String, _ reading: RecordTimes.Reading, records: RecordAnswerer) async -> RecordReply? {
        if let followUp = await followUp(message, reading, records: records) { return followUp }
        if let refusal = [first, second].lazy.compactMap({ records.notRecorded(RecordQuestion(measure: $0, work: .one, words: message)) }).first { return RecordReply(text: refusal) }
        guard case let .days(days) = reading else { return RecordReply(text: "I'm not sure which days you mean.") }
        return choice(first, second, days: days.first)
    }

    private func answer(_ question: RecordQuestion, days: [RecordDays], records: RecordAnswerer) async -> RecordReply {
        guard let text = await Self.answered(question, days, records) else {
            return RecordReply(text: "I couldn't work that out from your records. Try asking for one thing, like your HRV last night or your runs this month.")
        }
        topics.append(Asked(question: question, days: days, at: records.registry.now(), turnID: asking))
        let isNumber = question.measure.metric != nil
        return RecordReply(text: text, suggestions: isNumber ? Self.otherDays(for: question) : [], mayBeReworded: isNumber && !text.contains("\n"))
    }

    /// The answer, its dates with their year when the days go back about a year or more.
    private static func answered(_ question: RecordQuestion, _ days: [RecordDays], _ records: RecordAnswerer) async -> String? {
        let isLongAgo = days.contains { $0.first < RecordTimes.shifted(records.today, by: -330) }
        return await RecordAnswerer.$showsYears.withValue(isLongAgo) { await records.answer(question, days: days) }
    }

    // MARK: - Follow-ups

    private func recent(_ now: Date) -> Asked? {
        topics.last.flatMap { now.timeIntervalSince($0.at) < Self.memory ? $0 : nil }
    }

    /// "And yesterday?", "what about the night before?": the last question on other days.
    private func followUp(_ message: String, _ reading: RecordTimes.Reading, records: RecordAnswerer) async -> RecordReply? {
        guard Self.followsOn(message), let before = recent(records.registry.now()) else { return nil }
        guard case let .days(days) = reading, !days.isEmpty else { return nil }
        return await answer(before.question, days: days, records: records)
    }

    /// "And the night before?": a day earlier than the one day last asked about.
    private func nightBefore(_ message: String, records: RecordAnswerer) async -> RecordReply? {
        guard Self.followsOn(message), message.lowercased().contains(#/\b(night|day) before\b(?! last| yesterday)/#), let before = recent(records.registry.now()),
              before.days.first?.isOneDay ?? true else { return nil }
        let day = RecordTimes.shifted(before.days.first?.first ?? records.today, by: -1)
        return await answer(before.question, days: [RecordDays(first: day, last: day)], records: records)
    }

    private static func followsOn(_ message: String) -> Bool {
        message.split(separator: " ").count <= 8 && message.lowercased().starts(with: #/(and|or|what about|how about)\b/#)
    }

    // MARK: - Two questions at once

    /// "What was my HRV and how long did I sleep": each part answered, the
    /// second on the first's days when it names none. Nil unless both parts
    /// stand on their own.
    private func twoParts(_ message: String, records: RecordAnswerer) async -> RecordReply? {
        guard let cut = message.lowercased().firstMatch(of: #/(?:[?.;,]\s+(?:and\s+)?|\s+and\s+)(?:also\s+)?(?=(?:what|how|when|which|did|was|were)\b)/#)?.range, cut.lowerBound > message.startIndex else { return nil }
        let lowered = message.lowercased()
        let halves = [String(lowered[..<cut.lowerBound]), String(lowered[cut.upperBound...])]
        guard !halves[1].contains(#/\b(that|those|these|it|then)\b/#) else { return nil }
        var parts: [(question: RecordQuestion, days: [RecordDays])] = []
        for half in halves {
            guard case let .asks(question) = await sorter.sorting(of: half), case let .days(days) = times.reading(of: half, now: records.registry.now()) else { return nil }
            parts.append((question, days.isEmpty ? parts.first?.days ?? [] : days))
        }
        guard parts.count == 2, parts[0].question != parts[1].question else { return nil }
        for index in parts.indices { parts[index].question.words = halves[index] }
        guard let first = await Self.answered(parts[0].question, parts[0].days, records),
              let second = await Self.answered(parts[1].question, parts[1].days, records) else { return nil }
        return RecordReply(text: "\(first)\n\(second)")
    }

    // MARK: - Taps

    private func choice(_ first: RecordQuestion.Measure, _ second: RecordQuestion.Measure, days: RecordDays?) -> RecordReply {
        let when = days.map { $0.isOneDay ? " on \(RecordAnswerer.monthDay($0.first))" : " from \(RecordAnswerer.monthDay($0.first)) to \(RecordAnswerer.monthDay($0.last))" } ?? ""
        let suggestions = [first, second].filter { $0 != .untracked }.map { ReplySuggestion(label: $0.choiceLabel, message: $0.choiceMessage + when) }
        guard suggestions.count == 2 else { return RecordReply(text: "I'm not sure what you mean. Try asking another way.", suggestions: suggestions) }
        return RecordReply(text: "Did you mean \(suggestions[0].label) or \(suggestions[1].label)?", suggestions: suggestions)
    }

    private static func otherDays(for question: RecordQuestion) -> [ReplySuggestion] {
        let sport = question.measure.isWorkout && question.activity != .any ? " for my \(question.activity.noun)s" : ""
        return [7, 30].map { ReplySuggestion(label: "Past \($0) days", message: "My average \(question.measure.phrase.replacingOccurrences(of: "average ", with: ""))\(sport) over the past \($0) days") }
    }
}

extension RecordQuestion.Measure {
    var choiceLabel: String {
        switch self {
        case .why: "why your score is what it is"
        case .advice: "whether to train"
        case .overview: "how you're doing"
        case .usual: "how you compare with your usual"
        case .sleepSummary: "how you slept"
        case .workoutSummary: "your last workout"
        default: "your \(phrase)"
        }
    }

    fileprivate var choiceMessage: String {
        switch self {
        case .why: "Why is my recovery score what it is"
        case .advice: "Should I train today"
        case .overview: "How am I doing"
        case .usual: "How do I compare to my baseline"
        case .sleepSummary: "How did I sleep"
        case .workoutSummary: "How was my workout"
        case .activity: "How many steps today"
        case .fresh: "When will I be fresh"
        case .race: "What are my race predictions"
        case .device: "Is my strap connected"
        case .heartRateNow: "What is my heart rate right now"
        case .shortReading: "What was my last quick reading"
        case .lowestTime: "What time was my heart rate lowest"
        default: "What was my \(phrase)"
        }
    }
}
