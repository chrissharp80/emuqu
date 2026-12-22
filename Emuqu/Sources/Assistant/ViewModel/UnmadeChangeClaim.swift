import Foundation

/// A reply that says something was saved, changed or set is honest only when
/// a tool did it this turn. A model that answers "I've added milk to your
/// list" without a tool having done so leaves the user believing it. Read in
/// English, and only in answer to a yes to the app's question or a request
/// about something the app keeps (a list, note, alert, contact, memory), so a
/// rest day added to a plan written in the chat stands.
@MainActor
enum UnmadeChangeClaim {
    private static let claimedVerbs = #"(?:added|saved|removed|deleted|noted|set|started|updated|renamed|tagged|logged|scheduled|muted|cleared|changed|crossed|taken|marked|remembered|forgotten)"#
    private static let claimWording =
        #"\bi(?:'ve|\s+have)?\s+(?:just\s+|now\s+|also\s+|successfully\s+)*"# + claimedVerbs + #"\b(?!\s+up\b)"#
            + #"|\b(?:has|have|is|are)\s+(?:now\s+)?been\s+(?:successfully\s+)?"# + claimedVerbs + #"\b"#
            + #"|\bhere(?:'s|\s+is)\s+your\s+(?:updated|new)\b|\bi(?:'ll|\s+will)\s+(?:(?:remind|alert|notify|warn|tell)\s+you|let\s+you\s+know)\s+(?:when|if|once|at|every|to|as\s+soon)\b"#
    private static let notDoneWording = #"\b(?:haven't|have\s+not|hasn't|has\s+not|couldn't|could\s+not|can't|cannot|didn't|did\s+not|wasn't|not\s+been)\b"#

    private static let changeRequestWording = #"^(?:(?:hey|ok|okay)\s+)?(?:flo,?\s+)?(?:please\s+|(?:can|could|will|would)\s+you\s+(?:please\s+)?)?"#
        + #"(?:remember\s+(?:that|to|my)\b|remind\s+me\s+(?:to|at|when|in|every)\b|make\s+a\s+note\b|note\s+(?:that|to\s+self)\b|start\s+(?:a|an|my)\b.*\blist\b"#
        + #"|(?:tell|warn|alert|notify|let)\s+me\s+(?:know\s+)?(?:when|once|at|every|if\s+(?:i|it|my\s+(?:heart\s*rate|hr|pulse|power))\s+(?:go|goes|get|gets|hit|hits|drop|drops|reach|reaches))\b"#
        + #"|set\s+(?:me\s+)?(?:a|an)\s+(?:alert|alarm|reminder)\b|save\b.*\b(?:list|note)\b"#
        + #"|(?:add|put|stick|take|remove|delete|cross|scratch)\b.*\b(?:on|onto|to|off|from|in)\s+(?:my|the|our)\s+(?:[\w'-]+\s+){0,2}(?:list|groceries|notes|alerts|contacts|memory)\b)"#

    private static func wordingFound(_ pattern: String, in text: String) -> Bool {
        text.replacingOccurrences(of: "\u{2019}", with: "'").range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether any sentence of `reply` says a change was made or an alert set.
    static func claimsAChange(_ reply: String) -> Bool {
        reply.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).contains { wordingFound(claimWording, in: $0) && !wordingFound(notDoneWording, in: $0) }
    }

    /// Whether the latest message asks for a change, or says yes to the app's question.
    static func asksForAChange(_ conversation: some BidirectionalCollection<ChatTurn>) -> Bool {
        guard let latest = conversation.last(where: { $0.role == .user }) else { return false }
        if wordingFound(changeRequestWording, in: latest.text) { return true }
        let question = conversation.last { $0.role == .assistant }?.confirmationPrompt
        return question.map { AffirmationReply.isExplicitYes(latest.text, question: $0) } ?? false
    }

    /// Whether a tool call changed what it was asked to: its action declares
    /// a write for the call's operation (`FactResolverRegistry.write`), and
    /// its result is neither a refusal nor a wait for the user's yes.
    static func didChange(write: ActionWrite?, resultJSON: String) -> Bool {
        guard write?.changesSomething ?? false else { return false }
        return !resultJSON.contains("confirmation_required") && !resultJSON.contains("\"missingReason\"")
    }

    static let unmadeChangeReask = ChatTurn(role: .user, text: """
        You said a change was made, but no tool made one this turn. If the user asked for it, call the tool that does it now. \
        If there is none, say plainly that it wasn't done. No preamble.
        """)

    /// `reply` made honest. While the app's own question is waiting, only the
    /// sentences that claim the change go; otherwise the rest of such a reply
    /// (a list the model made up, say) goes with them.
    static func honestReply(to reply: String, awaitingYes: Bool) -> String {
        guard awaitingYes else { return String(localized: "I couldn't do that. Nothing was saved or changed.", bundle: LanguageManager.appBundle) }
        var kept = ""
        reply.enumerateSubstrings(in: reply.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence, !claimsAChange(sentence) { kept += sentence }
        }
        let text = kept.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? String(localized: "OK", bundle: LanguageManager.appBundle) : text
    }
}
