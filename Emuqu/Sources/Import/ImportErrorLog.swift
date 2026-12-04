import Foundation

/// What the debug log may say about a file the user picked to import. The log
/// is kept on disk and exported from Settings, and a picked file's name is
/// the user's own text ("Jane Doe HRV.csv"), so the log names the file's type
/// and never its name. A file-system error's description names the file ("The
/// file “…” couldn’t be opened"), and an import error's can quote the file's
/// own text, so an error is logged as its domain and code.
enum ImportErrorLog {
    /// The types the import screens read. Anything after the last dot of
    /// another name ("Jane.Doe") is part of the name, not a type.
    static let knownTypes: Set<String> = ["csv", "txt", "json", "gpx", "xml"]

    /// "a .csv file": the picked file's type when it is one the import
    /// screens read, without its name; "a file of another type" otherwise.
    static func file(_ url: URL) -> String {
        file(named: url.lastPathComponent)
    }

    /// `file(_:)` for a file known by its name alone.
    static func file(named name: String) -> String {
        let type = (name as NSString).pathExtension.lowercased()
        return knownTypes.contains(type) ? "a .\(type) file" : "a file of another type"
    }

    /// The error's domain and code, without its description.
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) code \(ns.code)"
    }

    /// Logs `skippedLine`, when there is one, at `level`.
    static func skipped(
        _ skipped: Int, of total: Int, in format: String, _ reason: String, level: DebugLogger.LogLevel = .info
    ) {
        guard let line = skippedLine(skipped, of: total, in: format, reason) else { return }
        debugLog(line, level: level)
    }

    /// How many of a file's `total` rows (or values) an importer left out
    /// and why, by count alone: never the rows' text. Nil when none were.
    static func skippedLine(_ skipped: Int, of total: Int, in format: String, _ reason: String) -> String? {
        guard skipped > 0 else { return nil }
        return "[Import] \(format): skipped \(skipped) of \(total) \(reason)"
    }
}
