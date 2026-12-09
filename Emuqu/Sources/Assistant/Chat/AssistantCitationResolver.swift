import Foundation
import os

/// Detects date references in assistant responses ("April 12, 2026", "Apr 12",
/// "yesterday") and rewrites them as Markdown links to a custom in-app URL
/// scheme (`flowrecovery://session/<uuid>`). The chat view intercepts that
/// scheme and opens a quick-view sheet for the matching session.
///
/// Run after the assistant text is final but before Markdown parsing so the
/// link runs flow naturally into the rendered AttributedString.
enum AssistantCitationResolver {
    static let urlScheme = "flowrecovery"
    static let sessionHost = "session"

    // Hoisted out of `annotate` so it is not allocated on every call.
    // `annotate` runs from ChatBubble's `renderedText` computed var, i.e. per
    // render — 50-200× during a streaming response. A fresh DateFormatter +
    // NSDataDetector each time is pure per-frame allocation churn.
    // Auto-updating calendar and time zone, so a time-zone change after
    // launch keys detected dates and archive entries in the zone the user
    // now sees (the day map's signature includes the zone, so it rebuilds).
    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.calendar = Calendar.autoupdatingCurrent
        f.timeZone = TimeZone.autoupdatingCurrent
        return f
    }()

    private static let dateDetector: NSDataDetector? =
        try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    /// Returns the input text with date references that match a session in
    /// the archive replaced by Markdown links. Text that doesn't match any
    /// session is returned unchanged. Text already inside markdown link syntax
    /// is skipped, so re-running on annotated text is a no-op.
    static func annotate(_ text: String, archive: SessionArchive) -> String {
        guard !text.isEmpty else { return text }
        let dayToSessionId = sessionsByDay(archive)
        guard !dayToSessionId.isEmpty, let detector = Self.dateDetector else { return text }
        let nsText = text as NSString
        let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }
        // Walk matches in reverse so substring offsets stay valid as we rewrite.
        var output = text
        for match in matches.reversed() {
            guard let date = match.date,
                  let sessionId = dayToSessionId[Self.dayKeyFormatter.string(from: date)],
                  let swiftRange = Range(match.range, in: output),
                  !isNotADay(output, range: swiftRange),
                  !isAlreadyInsideLink(output, range: swiftRange)
            else { continue }
            let original = String(output[swiftRange])
            let link = "[\(original)](\(urlScheme)://\(sessionHost)/\(sessionId.uuidString))"
            output.replaceSubrange(swiftRange, with: link)
        }
        return output
    }

    /// The day map plus what it was built from, so `annotate` — which runs
    /// per render while a reply streams — rebuilds it only when the archive
    /// gains, loses or re-dates an entry.
    private struct DayIndex: Sendable {
        let archive: ObjectIdentifier
        let signature: Int
        let map: [String: UUID]
    }

    private static let dayIndex = OSAllocatedUnfairLock<DayIndex?>(initialState: nil)

    /// A (yyyy-MM-dd) → most-recent-session-id map from the archive index,
    /// cached until any entry's id or display date changes.
    private static func sessionsByDay(_ archive: SessionArchive) -> [String: UUID] {
        let entries = archive.store.entries
        let signature = entrySignature(entries)
        let id = ObjectIdentifier(archive)
        if let cached = dayIndex.withLock({ $0 }), cached.archive == id, cached.signature == signature {
            return cached.map
        }
        let map = dayMap(entries)
        dayIndex.withLock { $0 = DayIndex(archive: id, signature: signature, map: map) }
        return map
    }

    /// Hash of every entry's (id, display date), in index order, and the
    /// current time zone the day keys are formed in. Count and
    /// newest date alone missed a re-dated older entry, which left citation
    /// links opening the wrong night. Kept in memory only, so the per-process
    /// `Hasher` seed does not matter.
    private static func entrySignature(_ entries: [SessionArchiveEntry]) -> Int {
        var hasher = Hasher()
        hasher.combine(TimeZone.current.identifier)
        hasher.combine(entries.count)
        for entry in entries {
            hasher.combine(entry.sessionId)
            hasher.combine(entry.displayDate)
        }
        return hasher.finalize()
    }

    /// First write wins, and the descending sort makes that the most recent
    /// session for the day.
    private static func dayMap(_ entries: [SessionArchiveEntry]) -> [String: UUID] {
        var out: [String: UUID] = [:]
        for entry in entries.sorted(by: { $0.displayDate > $1.displayDate }) {
            let key = Self.dayKeyFormatter.string(from: entry.displayDate)
            if out[key] == nil { out[key] = entry.sessionId }
        }
        return out
    }

    /// Times with no day ("7 am", "at 18:30", "noon") and lengths of time
    /// ("7 h 18 min"): the detector dates them today, which would link them
    /// to today's session.
    private static let timeOnlyPattern: NSRegularExpression? = attempt("AssistantCitationResolver.timeOnly") {
        try NSRegularExpression(
            pattern: #"\b\d{1,2}(:\d{2})?\s*[ap]\.?m\.?|\b\d{1,2}:\d{2}\b|\b\d{1,2}\s*h(ours?|rs?)?\b(\s*\d{1,2}\b)?(\s*m(in(ute)?s?)?\b)?|\bnoon\b|\bmidnight\b|\bat\b"#,
            options: [.caseInsensitive]
        )
    }

    /// True when the match is nothing but a time of day or a length of time.
    private static func isTimeOnly(_ matched: Substring) -> Bool {
        guard let pattern = timeOnlyPattern else { return false }
        let text = String(matched)
        let stripped = pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""
        )
        return !stripped.contains { $0.isLetter || $0.isNumber }
    }

    /// A match the detector dates that names no day: a time of day, a
    /// length of time, or a fraction.
    private static func isNotADay(_ text: String, range: Range<String.Index>) -> Bool {
        isTimeOnly(text[range]) || isBareFraction(text, range: range)
    }

    /// "4/5" with no year is a fraction or a score as often as a date ("4/5
    /// nights", "rated 4/5"), and the detector dates it. It is linked only
    /// where it reads as a date: after a date preposition ("on 11/24",
    /// "since 4/5") or as a list heading ("11/24: recovery 55").
    static func isBareFraction(_ text: String, range: Range<String.Index>) -> Bool {
        let matched = text[range].trimmingCharacters(in: .whitespaces)
        guard matched.range(of: #"^\d{1,2}/\d{1,2}$"#, options: .regularExpression) != nil else { return false }
        let before = String(text[..<range.lowerBound].suffix(16)).lowercased()
        let afterDatePreposition = before.range(of: #"\b(?:on|since|from|until|till|by|before|after|of)\s+$"#, options: .regularExpression) != nil
        let lineStart = before.range(of: #"(?:^|\n)\s*(?:[-*•]\s*)?$"#, options: .regularExpression) != nil
        let listHeading = lineStart && text[range.upperBound...].hasPrefix(":")
        return !(afterDatePreposition || listHeading)
    }

    /// Parses a `flowrecovery://session/<uuid>` URL and returns the session id.
    static func parseSessionURL(_ url: URL) -> UUID? {
        guard url.scheme == urlScheme, url.host == sessionHost else { return nil }
        let last = url.lastPathComponent
        return UUID(uuidString: last)
    }

    // MARK: - Private

    /// True when the date already sits inside Markdown link syntax: in a
    /// link's text (`[… date …](`) or in its target (`](… date …)`).
    /// Bracketed prose that is not a link (`[note: Apr 12`) is not skipped.
    private static func isAlreadyInsideLink(_ text: String, range: Range<String.Index>) -> Bool {
        isInsideLinkText(text, range: range) || isInsideLinkTarget(text, range: range)
    }

    /// An open `[` within 80 characters before the date with no `]` after it,
    /// and the link's `](` after the date with no bracket in between.
    private static func isInsideLinkText(_ text: String, range: Range<String.Index>) -> Bool {
        let start = text.index(range.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
        guard let open = text[start ..< range.lowerBound].lastIndex(of: "["),
              !text[open ..< range.lowerBound].contains("]")
        else { return false }
        let after = text[range.upperBound...]
        guard let close = after.range(of: "](") else { return false }
        let between = after[..<close.lowerBound]
        return !between.contains("[") && !between.contains("]")
    }

    /// A `](` within 200 characters before the date with no `)` after it.
    private static func isInsideLinkTarget(_ text: String, range: Range<String.Index>) -> Bool {
        let start = text.index(range.lowerBound, offsetBy: -200, limitedBy: text.startIndex) ?? text.startIndex
        guard let target = text[start ..< range.lowerBound].range(of: "](", options: .backwards) else { return false }
        return !text[target.upperBound ..< range.lowerBound].contains(")")
    }
}
