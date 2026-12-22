// How an Apple Intelligence reply stays inside its token cap and ends cleanly.

import Foundation

/// How an Apple Intelligence reply stays inside its token cap
/// (`AppleContextCompactor.responseReserve`, 512 tokens) and ends cleanly
/// when it does not. Foundation Models reports no error when generation
/// stops at `maximumResponseTokens`; the reply simply ends, often
/// mid-sentence.
enum AppleReplyTrimmer {
    /// Appended to the Apple instructions. 150 words is well under the cap
    /// in every shipped language (about 350 English words fit in 512 tokens,
    /// and fewer in German, Japanese, Korean or Chinese).
    static let lengthRule = """
    # Length
    Keep every answer under 150 words: a few short sentences or a short list. \
    Always finish your last sentence. If there is more worth saying, offer to go on.
    """

    private static let terminators: Set<Character> = [".", "!", "?", "…", "。", "！", "？", "؟"]
    /// Terminators that end a sentence without a following space.
    private static let wideTerminators: Set<Character> = ["。", "！", "？"]
    /// Characters that may close a sentence after its terminator.
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "»", "」", "』", "*", "_"]

    /// True when the reply is long enough that it may have been stopped by
    /// the cap: three quarters of it by the compactor's estimate, which runs
    /// low for dense text such as numbers.
    static func mayHaveReachedCap(_ reply: String) -> Bool {
        AppleContextCompactor.estimateTokens(reply) * 4 >= AppleContextCompactor.responseReserve * 3
    }

    /// The text the user is finally shown: the reply as it is, unless it may
    /// have been stopped by the cap and ends mid-sentence, in which case it
    /// ends at its last complete sentence or line.
    static func finalText(_ reply: String) -> String {
        guard mayHaveReachedCap(reply), !endsSentence(reply) else { return reply }
        let complete = completePrefix(of: reply).trimmingCharacters(in: .whitespacesAndNewlines)
        return complete.isEmpty ? reply : complete
    }

    /// True when the reply's last visible character ends a sentence.
    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.reversed().first(where: { !closers.contains($0) }) else { return false }
        return terminators.contains(last)
    }

    /// The longest prefix of `text` that ends at a sentence or line end. A
    /// "." counts only once the next character is a space, so "3.5" is not
    /// split while it streams; "。", "！" and "？" count at once.
    static func completePrefix(of text: String) -> String {
        var end = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            index = text.index(after: index)
            if let boundary = sentenceEnd(after: char, at: index, in: text) { end = boundary }
        }
        return String(text[..<end])
    }

    /// Where a sentence or line ends when `char` sits just before `index`, or
    /// nil when it does not end one there.
    private static func sentenceEnd(after char: Character, at index: String.Index, in text: String) -> String.Index? {
        if char.isNewline { return index }
        guard terminators.contains(char) else { return nil }
        let closed = afterClosers(in: text, from: index)
        let followedBySpace = closed < text.endIndex && text[closed].isWhitespace
        return wideTerminators.contains(char) || followedBySpace ? closed : nil
    }

    private static func afterClosers(in text: String, from start: String.Index) -> String.Index {
        var index = start
        while index < text.endIndex, closers.contains(text[index]) {
            index = text.index(after: index)
        }
        return index
    }
}
