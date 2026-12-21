// Spotting a reply that announced a tool call without making one, and whether
// the user asked for live data, the only case worth a forced retry.

import Foundation

extension AssistantViewModel {
    // MARK: - Announce-but-don't-call detection

    /// True if the round's text response looks like the model
    /// announced a tool call without actually issuing one. We match
    /// short, prefix-anchored phrases so we don't false-positive on
    /// e.g. "Calling that out as an issue" (longer sentence, different
    /// verb sense). Pattern set tracked against real grok outputs
    /// from a walk session.
    static func looksLikeAnnounceButDidntCall(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count < 200 else { return false }
        if strongAnnounceTriggers.contains(where: trimmed.contains) { return true }
        guard trimmed.count <= 48 else { return false }
        return weakAnnounceTriggers.contains(where: trimmed.hasPrefix)
    }

    /// STRONG triggers — unambiguous tool announcements (they name a live tool
    /// or a fetch). If the model said any of these and then didn't call a
    /// tool, it's an announce-without-call regardless of length.
    private static let strongAnnounceTriggers = [
        "calling get_workout_live",
        "calling live snapshot",
        "calling the live snapshot",
        "calling live_snapshot",
        "pulling fresh",
        "pulling the live",
        "pulling a live",
        "getting the live",
        "fetching live",
        "fetching the live"
    ]

    /// WEAK triggers — generic "let me …" openers. These ALSO begin many
    /// perfectly good complete answers ("Let me check your sleep trend — it's
    /// been climbing all week"). They only count as announce-without-call when
    /// the text is essentially JUST the announcement, which is why the caller
    /// guards on a short length: a real answer that merely opens with "let me
    /// check" is never clobbered.
    private static let weakAnnounceTriggers = [
        "let me grab",
        "let me check",
        "let me pull",
        "let me get",
        "i'll call",
        "i'll grab",
        "i'll fetch",
        "i'll pull"
    ]

    /// True if the last user turn looked like a request for live /
    /// current data — the only context in which announce-but-don't-do
    /// is a bug worth retrying for. Stress / personal / casual chat
    /// where the model says "Let me check on that" shouldn't trigger
    /// a forced tool call.
    ///
    /// Multi-word phrases match as substrings; single metric words match
    /// whole words only, so "battle", "space" or "concurrent" do not count.
    static func lastUserAskedForLiveData(_ userText: String) -> Bool {
        let t = userText.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if liveDataPhrases.contains(where: t.contains) { return true }
        let words = Set(t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        return !liveDataWords.isDisjoint(with: words)
    }

    private static let liveDataPhrases = [
        "what's my", "whats my", "what is my", "right now", "heart rate",
        "where am i", "what street", "how am i doing", "training load"
    ]

    private static let liveDataWords: Set<String> = [
        "current", "currently", "live", "hr", "tsb", "atl", "ctl", "rmssd", "pace"
    ]
}
