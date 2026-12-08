import Foundation

/// A change the user asked for out loud in words the app can read itself: an
/// alert for the workout being recorded, or a line on one of their lists.
///
/// It takes the same step as a model's tool call: the app asks its own
/// question, and only the user's "yes" to it makes the change
/// (`AssistantActionConfirmations`). Anything the app is not sure of reads as
/// nil and goes to the model.
enum SpokenRequest: Equatable {
    case workoutAlert(String)
    case listAdd(items: [String], list: String?, mayStart: Bool)
    case listRemove(items: [String], list: String?)
    case listRead(list: String?)

    /// What `text` asks for, or nil. Alerts are read only while a workout records.
    static func readAloud(_ text: String, live: AssistantContext.LiveWorkoutSnapshot?) -> SpokenRequest? {
        let said = text.trimmingCharacters(in: CharacterSet(charactersIn: ".?!, \n\t")).replacingOccurrences(of: "\u{2019}", with: "'")
        if let live, let alert = alertWords(said, live: live) { return .workoutAlert(alert) }
        return listRequest(said)
    }

    /// The capture groups of `pattern` over the whole of `text`, "" for one
    /// that took no part; nil when it does not match.
    private static func spokenGroups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = DebugLogger.compiledPattern("(?i)^" + politeOpening + pattern + politeClosing + "$"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1 ..< match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static let politeOpening = #"(?:(?:hey|ok|okay)\s+)?(?:flo,?\s+)?(?:please\s+|(?:can|could|will|would)\s+you\s+(?:please\s+)?)?"#
    private static let politeClosing = #"(?:,?\s+(?:please|thanks|thank\s+you))?"#

    // MARK: Alerts
    //
    // Each form is the whole request, and the app writes the alert itself
    // from what it understood ("heart rate under 120"), so its question says
    // what will be set rather than repeating the user's words. A pace, "another
    // 2 miles", "2 miles to go" or two limits at once fit none of them.

    private static let tellMe = #"(?:(?:tell|warn|alert|notify|remind|let|buzz|ping|shout\s+at)\s+me(?:\s+know)?|give\s+me\s+a\s+(?:heads\s+up|shout|nudge))\s+"#
    private static let ifOrWhen = #"(?:if|when|once|whenever)\s+"#
    private static let beats = #"(\d{2,3})(?:\s*(?:bpm|beats(?:\s+(?:per|a)\s+minute)?))?"#
    private static let heartRate = #"(my\s+(?:heart\s*rate|hr|pulse)|i|i'm|it)\s+(?:ever\s+)?"#
    private static let heartRateRises = tellMe + ifOrWhen + heartRate + #"(?:(?:(?:goes|go|gets|get|is|am|climbs|rises)\s+)?(?:over|above|past|up\s+to)|hits?|reach(?:es)?|gets?\s+to)\s+"# + beats
    private static let heartRateFalls = tellMe + ifOrWhen + heartRate + #"(?:(?:goes|go|gets|get|is|am|drops|drop|falls|fall|comes|come)\s+)?(?:(?:back\s+)?(?:under|below|down\s+to)|(?<=drops\s|drop\s|falls\s|fall\s)to)\s+"# + beats
    private static let keepHeartRate = #"(?:keep|hold)\s+(my\s+(?:heart\s*rate|hr|pulse)|me|it)\s+(under|below|above|over)\s+"# + beats
    private static let amount = #"(\d+(?:\.\d+)?)\s*"#
    private static let distanceMark = tellMe + #"(?:at|"# + ifOrWhen + #"(?:i|we)(?:'ve|\s+have)?\s+(?:hit|reach|reached|get\s+to|got\s+to|pass|passed|run|done|gone|walked|ridden|covered))\s+"# + amount + #"(miles?|k|kms?|kilomet(?:er|re)s?)"#
    private static let timeMark = tellMe + #"(at|every|"# + ifOrWhen + #"(?:i|we|it)(?:'ve|\s+have)?\s+(?:hit|hits|reach|reaches|reached|get\s+to|gets\s+to|(?:been\s+(?:going|running|walking|riding|out|at\s+it)\s+(?:for\s+)?)))\s*"# + amount + #"(minutes?|mins?|hours?)"#

    private static func alertWords(_ said: String, live: AssistantContext.LiveWorkoutSnapshot) -> String? {
        let digits = SpelledNumberNormalizer.normalizeWithRewrites(said).text
            .replacingOccurrences(of: #"(?i)(?<!half\s)(?<!half\s\s)\ban\s+hour\b"#, with: "1 hour", options: .regularExpression)
        return heartRateAlert(digits, live: live) ?? markAlert(digits, live: live)
    }

    /// With a power meter on, only a limit that says "heart rate" is one.
    private static func heartRateAlert(_ said: String, live: AssistantContext.LiveWorkoutSnapshot) -> String? {
        let keep = spokenGroups(keepHeartRate, said)
        let warnsAbove: Bool
        guard let found = spokenGroups(heartRateRises, said) ?? spokenGroups(heartRateFalls, said) ?? keep, let bpm = found.last.flatMap(Int.init),
              (40 ... 230).contains(bpm), live.powerWatts == nil || found[0].lowercased().hasPrefix("my") else { return nil }
        if let keep { warnsAbove = ["under", "below"].contains(keep[1].lowercased()) } else { warnsAbove = spokenGroups(heartRateRises, said) != nil }
        return warnsAbove ? "heart rate over \(bpm)" : "heart rate under \(bpm)"
    }

    /// A distance or time into this workout that is still to come.
    private static func markAlert(_ said: String, live: AssistantContext.LiveWorkoutSnapshot) -> String? {
        if let found = spokenGroups(distanceMark, said), let count = Double(found[0]) {
            let miles = found[1].lowercased().hasPrefix("mi")
            return count * (miles ? UnitConstants.metersPerMile : 1_000) > live.distanceMeters ? "\(found[0]) \(miles ? "miles" : "km")" : nil
        }
        guard let found = spokenGroups(timeMark, said), let count = Double(found[1]), count > 0 else { return nil }
        let hours = found[2].lowercased().hasPrefix("h")
        let words = "\(found[1]) \(hours ? "hours" : "minutes")"
        if found[0].lowercased() == "every" { return "every \(words)" }
        return count * (hours ? 3_600 : 60) > Double(live.elapsedSeconds) ? words : nil
    }

    // MARK: Lists

    private static let listName = #"(?:(?:my|the|our)\s+)(?:([a-z'-]+(?:\s+[a-z'-]+)?)\s+)?list"#
    private static let groceries = #"\b(my|the|our)\s+groceries$"#

    private static func listRequest(_ text: String) -> SpokenRequest? {
        let said = text.replacingOccurrences(of: groceries, with: "$1 grocery list", options: [.regularExpression, .caseInsensitive])
        let request = listChange(said) ?? startRequest(said)
        switch request {
        case let .listAdd(_, name?, _), let .listRemove(_, name?), let .listRead(name?): return SpokenList.isAppWord(name) ? nil : request
        default: return request
        }
    }

    private static func listChange(_ said: String) -> SpokenRequest? {
        if let found = spokenGroups(#"(?:add|put|stick)\s+(.+?)\s+(?:to|on|onto|in)\s+"# + listName, said) {
            return withListItems(found[0]) { .listAdd(items: $0, list: spokenListName(found[1]), mayStart: SpokenList.isEverydayName(found[1])) }
        }
        if let found = spokenGroups(#"(?:take|remove|delete|cross|scratch|get\s+rid\s+of)\s+(.+?)\s+(?:off\s+of|off|from)\s+"# + listName, said) {
            return withListItems(found[0]) { .listRemove(items: $0, list: spokenListName(found[1])) }
        }
        if let found = spokenGroups(#"(?:read(?:\s+(?:me|out|back))*|(?:tell\s+me\s+)?what(?:'s|s|\s+is|\s+do\s+i\s+have)\s+on|what's\s+left\s+on)\s+"# + listName + #"(?:\s+(?:back|out|to\s+me|so\s+far|right\s+now))*"#, said) {
            return .listRead(list: spokenListName(found[0]))
        }
        return nil
    }

    /// "start a grocery list with milk", "make a list called race day". "Make
    /// me a packing list" asks for one to be written, which is the model's.
    private static func startRequest(_ said: String) -> SpokenRequest? {
        if let found = spokenGroups(#"(?:start|make|create)\s+(?:a|an)\s+(?:new\s+)?list\s+(?:called|named)\s+([a-z'-]+(?:\s+[a-z'-]+)?)"#, said) {
            return .listAdd(items: [], list: found[0], mayStart: true)
        }
        guard let found = spokenGroups(#"(?:start\s+(?:a|an|my)\s+(?:new\s+)?|(?:make|create)\s+a\s+new\s+)([a-z'-]+(?:\s+[a-z'-]+)?)\s+list(?:\s+with\s+(.+?)(?:\s+(?:on|in)\s+it)?)?"#, said) else { return nil }
        guard !found[1].isEmpty else { return .listAdd(items: [], list: found[0], mayStart: true) }
        return withListItems(found[1]) { .listAdd(items: $0, list: found[0], mayStart: true) }
    }

    private static func spokenListName(_ name: String) -> String? { name.isEmpty ? nil : name }

    /// The request for the items as they were said: "mac and cheese" stays
    /// one line, since only the user knows whether it is one thing. Words that
    /// point at something ("that", "the last item", "what I need") need the
    /// conversation, so they go to the model.
    private static func withListItems(_ said: String, _ request: ([String]) -> SpokenRequest) -> SpokenRequest? {
        let items = said.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"(?i)^(?:and\s+)?(?:(?:some|the|a|an|my)\s+)?"#, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }
        let points = #"(?i)\b(?:it|this|that|these|those|them|him|her|everything|something|anything|items?|things?|stuff|same|another|what|whatever|the\s+rest|last|first|all|both|number|top|bottom)\b"#
        guard !items.isEmpty, said.count <= 120, said.range(of: points, options: .regularExpression) == nil else { return nil }
        return request(items)
    }
}
