import Foundation

/// A refusal is honest only after a lookup came back empty. A model that
/// answers "I don't have that data" without calling a single tool has not
/// looked: the app holds every night, workout and walk the user recorded,
/// and the catalog can reach them. When a round ends that way, the app takes
/// the refusal off the screen and asks the model, once per turn, to call the
/// tools that answer. The tools then run through the loop like any other
/// call, with its consent, budget and audit checks.
@MainActor
enum BlindRefusalPolicy {
    /// Phrases a refusal of the user's own recorded data takes. The prompt
    /// prescribes the first; the rest are what models write instead, in the
    /// languages the app ships. Saying the app lacks a feature ("exporting
    /// isn't available in the app") is not one; access to the user's own
    /// data is read by `accessRefusal`.
    static let refusalMarkers: [String] = [
        "don't have that data", "do not have that data", "don't have that information", "do not have that information",
        "don't have data", "don't have any data",
        "no data available", "don't have the data", "can't see that data",
        "no tengo esos datos", "no tengo datos", "je n'ai pas ces données", "je n'ai pas de données",
        "habe ich keine daten", "diese daten habe ich nicht", "non ho questi dati", "non ho dati",
        "não tenho esses dados", "não tenho dados", "このデータはありません", "データがありません", "我没有这些数据", "没有数据"
    ]

    /// "I don't have access to your sleep history", to "that data", to "the
    /// HRV": access to anything but what the app does not hold (another
    /// service's account, the web, medical records). A refusal is only ever
    /// re-asked when no lookup ran this turn (`reask`), so one that follows
    /// an empty lookup stands.
    static let accessRefusal =
        #"\b(?:don't|do\s+not|can't|cannot)\s+(?:have\s+access\s+to|access)\s+(?:your|that|this|the|any)\s+"#
            + #"(?!(?:\w+\s+)?(?:account|accounts|password|bank|email|inbox|internet|web|medical\s+records|health\s+records|garmin|strava|whoop|oura|polar\s+flow|fitbit|camera|contacts|calendar)\b)"#

    /// Whether `text` refuses the user's data.
    static func isRefusal(_ text: String) -> Bool {
        let normalized = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        return refusalMarkers.contains { normalized.contains($0) }
            || normalized.range(of: accessRefusal, options: .regularExpression) != nil
    }

    /// The re-ask, or nil when the round may stand: it is not a refusal, or
    /// a tool already ran this turn.
    static func reask(roundText: String, lookedUp: Bool) -> ChatTurn? {
        guard isRefusal(roundText), !lookedUp else { return nil }
        return ChatTurn(role: .user, text: instruction)
    }

    private static let instruction = """
        You said you don't have that data without calling any tool. The app holds every night, workout and walk the user recorded. \
        Call the tools that answer the question now (by date for a specific day, recent with a period for several nights) and answer with the numbers, \
        no preamble. Say the data isn't there only if the tools return nothing for it.
        """
}
