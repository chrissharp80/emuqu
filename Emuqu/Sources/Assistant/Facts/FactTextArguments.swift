import Foundation

/// The one way a fact resolver cleans a model-supplied free-text argument
/// before it is shown in the app's question or stored.
///
/// Tool arguments are written by a language model, so any text can arrive,
/// including text a web page or an email planted. A stored label, name or
/// note is shown in lists and read back into later prompts, so control
/// characters (a carriage return, an escape, a bell), bidirectional overrides
/// that make a label read differently from what it holds, and line breaks in
/// a one-line field never reach storage. Each caller cleans the argument
/// before checking its length and before building its confirmation question,
/// so the user agrees to exactly the text that is kept.
enum FactTextArgument {
    /// One line: line breaks and tabs become spaces, other control and
    /// direction-override characters are dropped, runs of spaces fold to one,
    /// and the ends are trimmed. Empty for nil.
    static func singleLine(_ raw: String?) -> String {
        let cleaned = String(String.UnicodeScalarView((raw ?? "").unicodeScalars.compactMap(singleLineScalar)))
        return cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Several lines: line breaks are kept as "\n", other control and
    /// direction-override characters are dropped, and the ends are trimmed.
    /// Empty for nil.
    static func multiLine(_ raw: String?) -> String {
        let unified = (raw ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let cleaned = String(String.UnicodeScalarView(unified.unicodeScalars.compactMap(multiLineScalar)))
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `singleLine`, cut to at most `limit` characters, or nil when nothing
    /// is left. For a label the app keeps without asking: a long one is
    /// shortened rather than refused.
    static func label(_ raw: String?, limit: Int) -> String? {
        let line = singleLine(raw)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }

    private static func singleLineScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        if isLineBreak(scalar) || scalar == "\t" { return " " }
        return isDropped(scalar) ? nil : scalar
    }

    private static func multiLineScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        if isLineBreak(scalar) { return "\n" }
        if scalar == "\t" { return " " }
        return isDropped(scalar) ? nil : scalar
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        lineBreaks.contains(scalar.value)
    }

    /// LF, VT, FF, CR, NEL, and the line and paragraph separators.
    private static let lineBreaks: Set<UInt32> = [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029]

    /// Control characters (Unicode category Cc) and the bidirectional
    /// embedding, override and isolate marks. Joiners stay, since emoji
    /// sequences need them.
    private static func isDropped(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control
            || directionMarks.contains(scalar.value) || directionIsolates.contains(scalar.value)
    }

    private static let directionMarks: ClosedRange<UInt32> = 0x202A ... 0x202E
    private static let directionIsolates: ClosedRange<UInt32> = 0x2066 ... 0x2069
}
