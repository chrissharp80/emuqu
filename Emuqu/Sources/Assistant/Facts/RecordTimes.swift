import Foundation
import JavaScriptCore

/// A run of local days, both included, as `yyyy-MM-dd`.
struct RecordDays: Equatable, Sendable {
    let first: String
    let last: String

    /// Every record there is.
    static func all(to today: String) -> RecordDays { RecordDays(first: "2000-01-01", last: today) }

    var isOneDay: Bool { first == last }
    /// The form `PeriodParser` reads.
    var period: String { isOneDay ? first : "\(first)..\(last)" }
}

/// One time the recognizer found.
struct RecordTimeFound: Decodable {
    struct Value: Decodable {
        let type: String
        var timex: String?
        var start: String?
        var end: String?
        var value: String?
        var mod: String?

        private enum CodingKeys: String, CodingKey {
            case type, timex, start, end, value, mod = "Mod"
        }
    }

    let text: String
    let start: Int
    let values: [Value]?
}

/// The times an English question names, as the days the app files records under.
///
/// Microsoft's date-time recognizer (`QuestionTimes.js`, MIT) finds and
/// resolves the words; this maps what it returns onto records: a night belongs
/// to the morning it ended, and nothing lies after today.
@MainActor
final class RecordTimes {
    enum Reading: Equatable {
        case days([RecordDays])
        /// A time was named that could not be resolved, so the question is not answered from records.
        case unresolved
    }

    private lazy var recognizer: JSValue? = {
        guard let url = Bundle.main.url(forResource: "QuestionTimes", withExtension: "js"),
              let script = attempt("RecordTimes.load", { try String(contentsOf: url, encoding: .utf8) }),
              let context = JSContext() else { return nil }
        context.evaluateScript(script)
        guard let function = context.objectForKeyedSubscript("readTimes"), !function.isUndefined else { return nil }
        return function
    }()

    private func found(in text: String, now: Date) -> [RecordTimeFound]? {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: now)
        guard let recognizer, let year = day.year, let month = day.month, let dayOfMonth = day.day,
              let json = recognizer.call(withArguments: [text, year, month, dayOfMonth])?.toString() else { return nil }
        return attempt("RecordTimes.decode") { try JSONDecoder().decode([RecordTimeFound].self, from: Data(json.utf8)) }
    }

    /// Whether the message names a time and nothing else: "and yesterday?", "what about last week".
    func namesOnlyATime(_ message: String, now: Date) -> Bool {
        let text = RecordTimeWords.forRecognizer(message, now: now)
        guard let found = found(in: text, now: now), !found.isEmpty else { return false }
        let rest = found.reduce(text) { $0.replacingOccurrences(of: $1.text, with: " ") }
        return rest.split { !$0.isLetter && !$0.isNumber }.allSatisfy { Self.joiningWords.contains(String($0)) }
    }

    private static let joiningWords: Set<String> = ["and", "or", "what", "how", "about", "for", "on", "in", "over", "during", "the", "then"]

    func reading(of question: String, now: Date) -> Reading {
        guard let found = found(in: RecordTimeWords.forRecognizer(question, now: now), now: now) else { return .unresolved }
        let today = FactLocalDay.formatter().string(from: now)
        let reading = Self.reading(of: found, today: today)
        // "The night I had drinks", "the day of my race": a day the dates can't place, not last night.
        if reading == .days([]), !question.lowercased().contains(#/\b\w+est\b|\b(most|worst|least)\b/#), question.lowercased().contains(#/\b(the|that) (night|day|morning) (that |when |of |after |before )?(i|we|my|the) /#) { return .unresolved }
        // "Two nights ago" ended the morning after "two days ago".
        guard question.lowercased().contains("nights ago"), case let .days(days) = reading else { return reading }
        return .days(days.map { Self.morningAfter($0, today: today) })
    }

    static func reading(of found: [RecordTimeFound], today: String) -> Reading {
        var days: [RecordDays] = []
        for (index, time) in found.enumerated() where !namesNoDay(time) {
            let isNight = isBareNight(time)
            // "Christmas night" is the morning after Christmas; "shortest night" names no day.
            if isNight, index == 0 || days.isEmpty || !follows(time, found[index - 1]) { continue }
            guard let named = isNight ? days.popLast().map({ morningAfter($0, today: today) }) : resolve(time, today: today) else { return .unresolved }
            days.append(named)
        }
        return .days(days)
    }

    /// A length, a clock time or a part of the day picks no day of its own: "my morning run yesterday".
    private static func namesNoDay(_ time: RecordTimeFound) -> Bool {
        !isBareNight(time) && ["duration", "set", "time", "timerange", "datetime"].contains(time.values?.first?.type)
    }

    /// "night" on its own, as in "christmas night".
    private static func isBareNight(_ time: RecordTimeFound) -> Bool {
        time.values?.first?.type == "timerange" && time.values?.first?.timex == "TNI"
    }

    private static func follows(_ time: RecordTimeFound, _ previous: RecordTimeFound) -> Bool {
        time.start <= previous.start + previous.text.count + 1
    }

    /// The latest reading that had begun by today.
    private static func resolve(_ time: RecordTimeFound, today: String) -> RecordDays? {
        let begun = (time.values ?? []).compactMap { value -> (value: RecordTimeFound.Value, start: String)? in
            guard let start = value.start ?? value.value, start.first?.isNumber == true, start.prefix(10) <= today else { return nil }
            return (value, String(start.prefix(10)))
        }
        guard let latest = begun.max(by: { $0.start < $1.start }) else { return nil }
        let start = latest.start
        let days = switch latest.value.type {
        case "datetimerange": RecordDays(first: start, last: start)
        case "daterange": range(latest.value, start: start, text: time.text, today: today)
        default: RecordDays(first: start, last: start)
        }
        // "New Year's Eve" names an evening, so the night that followed.
        return latest.value.timex?.hasSuffix("TNI") == true || time.text.hasSuffix(" eve") ? morningAfter(days, today: today) : days
    }

    /// The recognizer's ranges end the day after a named week or month. "The
    /// past 7 days" comes as 7 days ago to today, and "Feb 1 to Feb 20" as
    /// those two days. "Past week" comes as the calendar week before this one;
    /// here it is the 7 days to today.
    private static func range(_ value: RecordTimeFound.Value, start: String, text: String, today: String) -> RecordDays {
        if text.hasPrefix("past "), let length = ["past week": 7, "past month": 30, "past year": 365][text] {
            return RecordDays(first: shifted(today, by: 1 - length), last: today)
        }
        guard value.mod != "since", let end = value.end.map({ String($0.prefix(10)) }) else { return RecordDays(first: start, last: today) }
        guard value.timex?.hasPrefix("(") == true else { return RecordDays(first: start, last: min(shifted(end, by: -1), today)) }
        return end == today ? RecordDays(first: shifted(start, by: 1), last: today) : RecordDays(first: start, last: min(end, today))
    }

    private static func morningAfter(_ days: RecordDays, today: String) -> RecordDays {
        RecordDays(first: min(shifted(days.first, by: 1), today), last: min(shifted(days.last, by: 1), today))
    }

    static func shifted(_ day: String, by count: Int) -> String {
        let formatter = FactLocalDay.formatter()
        guard let date = formatter.date(from: day), let moved = Calendar.current.date(byAdding: .day, value: count, to: date) else { return day }
        return formatter.string(from: moved)
    }
}
