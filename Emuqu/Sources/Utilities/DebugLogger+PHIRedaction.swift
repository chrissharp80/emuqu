// Taking health values out of a log line before it is persisted or exported: metric
// names, the delimiter-agnostic value patterns, the loggable-key allowlist, and the
// compiled-pattern cache other files' regexes share.

import Foundation
import os
import UIKit

@MainActor
extension DebugLogger {
    /// Replace the health values in a log line by `<redacted>`, keeping the
    /// names and separators so the line still reads.
    ///
    /// Default-deny for named values: every `key=<number>` or
    /// `key: <number>` is redacted unless the key's last word is on
    /// `loggableKeyWords`, a short allow-list of counts and identifiers
    /// (`beatCount=`, `attempt=`, `schemaVersion=`). A key nobody listed
    /// (`nadir=`, `perceivedReadiness=`, `restingHR=`, `total=` sleep
    /// minutes) is redacted without anyone having to name it. Prose forms
    /// with no `=`/`:` ("RMSSD 42ms < baseline 55ms") are caught by metric
    /// name (`metricValuePattern`), and any number followed by `bpm` by its
    /// unit. Numbers chained to a redacted one ("42.0→51.3", "[42, 51]")
    /// go with it, and coordinates last.
    nonisolated static func scrubPHI(_ line: String) -> String {
        var out = replacing(line, metricValuePattern, with: "$1<redacted>")
        out = redactUnlistedKeyValues(in: out)
        out = replacing(out, heartRateUnitPattern, with: "<redacted>$1")
        out = redactValueChains(in: out)
        // Bare lat/lon coordinate pairs (lat=37.123 lon=-122.456 etc.)
        return replacing(
            out,
            #"(?i)(\b(?:lat|lon|latitude|longitude|coord(?:inate)?)\s*[:=]?\s*)[-+]?\d+\.\d+"#,
            with: "$1<redacted>"
        )
    }

    /// Health-metric names. `baseline` and `readiness` are included because
    /// they name a health value in our logs. `\w*score` covers bare `score=`
    /// and camel-case names such as `frozenScore=` (recovery-score values).
    /// The names matter for prose ("nadir 48", "sleep 412 min", "RR 850ms");
    /// a named `key=value` is redacted by default (`keyValuePattern`).
    /// `metricPattern` joins them, in this order, into one alternation.
    nonisolated static let metricNames: [String] = [
        #"RMSSD"#, #"SDNN"#, #"pNN50"#, #"HRV"#, #"RHR"#, #"resting\s*HR"#, #"heart\s*rate"#, #"HR"#,
        #"alpha1"#, #"DFA"#, #"SpO2"#, #"respiratory\s*rate"#, #"respiration"#, #"temperature"#,
        #"wrist\s*temp"#, #"breath"#, #"composite"#, #"recovery\s*score"#, #"readiness"#, #"sleep\s*score"#,
        #"\w*score"#, #"baseline"#, #"TSB"#, #"ATL"#, #"CTL"#, #"hrTSS"#, #"TRIMP"#, #"RR"#, #"nadir"#,
        #"sleep"#, #"deep"#, #"REM"#, #"weight"#, #"VO2\s*max"#, #"FTP"#, #"LTHR"#, #"calories"#
    ]

    nonisolated private static let metricPattern = "(?:" + metricNames.joined(separator: "|") + ")"

    nonisolated private static let unitPattern = #"(?:\s*(?:ms|bpm|BPM|%|°[CF]|min|h|points?))?"#

    /// The separator between the metric name and the number is
    /// DELIMITER-AGNOSTIC: `:`, `=`, `->`, `→`, `<`, `>`, or plain whitespace
    /// all count. Matching only `:`/`=` would let the dominant prose
    /// form ("RMSSD 42ms < baseline 55ms", "RMSSD 42.0→51.3") leak raw HRV
    /// into the user-exportable debug_log.txt.
    nonisolated private static let separatorPattern = #"\s*(?:[:=]|->|→|<|>)?\s*"#

    /// A metric name, a separator and a number with an optional unit; the
    /// number is what `scrubPHI` replaces, group 1 is what it keeps.
    nonisolated static let metricValuePattern =
        "(?i)(\\b\(metricPattern)\\b\(separatorPattern))[-+]?\\d+(?:\\.\\d+)?\(unitPattern)"

    /// A number joined to an already-redacted value by an arrow, comparator,
    /// `to`, `vs`, comma, slash or range dash; `redactValueChains` replaces
    /// the number.
    nonisolated static let valueChainPattern =
        "(?i)(<redacted>\\s*(?:->|→|<|>|to|vs\\.?|,|/|-|–)\\s*)[-+]?\\d+(?:\\.\\d+)?\(unitPattern)"

    /// A named value: group 1 the key, group 2 the number with any unit
    /// letters glued to it. The key starts with a letter and follows no word
    /// character or dot; the number may sit after `Optional(` or `[`, and
    /// must not run on into more of a word, a decimal, or a UUID's next
    /// group (`12345678-ABCD-`), so an identifier is not cut in half.
    nonisolated static let keyValuePattern =
        #"(?<![\w.])([A-Za-z_][A-Za-z0-9_]*)\s*[:=]\s*(?:Optional\()?\[?([-+]?\d+(?:\.\d+)?[A-Za-z%°]*)(?![\w]|\.\d|-[0-9A-Fa-f]{4}-)"#

    /// Any number or range ("60-70") given in beats per minute, whatever
    /// names it: the numbers go, the unit (group 1) stays.
    nonisolated static let heartRateUnitPattern = #"(?<![\w.])[-+]?\d+(?:\.\d+)?(?:\s*[-–]\s*\d+(?:\.\d+)?)?(\s*(?:bpm|BPM))\b"#

    /// Key words whose numbers are counts, identifiers or timing, not a
    /// health value, matched against a key's last word, lower-cased
    /// (`lastKeyWord`). Every other named number is redacted.
    nonisolated static let loggableKeyWords: Set<String> = [
        "count", "counts", "n", "attempt", "attempts", "retry", "retries", "tries", "failures",
        "generation", "gen", "version", "versions", "schema", "code", "status", "build",
        "bytes", "kb", "mb", "size", "index", "idx", "indices", "page", "pages", "batch", "limit", "cap",
        "queue", "pending", "tick", "ticks", "depth", "latency", "timeout", "delay",
        "session", "sessions", "id", "ids", "file", "files", "entry", "entries", "records", "items", "rows",
        "segments", "chunks", "points", "samples", "beats", "fixes", "buffers", "frames", "channels",
        "devices", "recordings", "copies", "backups", "uploaded", "deleted", "pushed", "saved", "saves",
        "removed", "written", "rewritten", "fetched", "received", "dropped", "skipped", "merged",
        "restored", "reported", "streamed",
        // Code timing, microphone level and text lengths: what voice and
        // performance triage reads. A camelCase key is matched on its last
        // word, so "rate" can't go here: it would let `heartRate=` through.
        "elapsed", "rms", "chars", "characters", "transcript", "tokens"
    ]

    /// The last word of a camelCase or snake_case key, lower-cased:
    /// `beatCount` → `count`, `rr_points` → `points`, `maxHR` → `hr`.
    nonisolated static func lastKeyWord(_ key: String) -> String {
        let tail = key.split(separator: "_").last.map(String.init) ?? key
        let start = tail.indices.last { index in
            tail[index].isUppercase && (index == tail.startIndex || !tail[tail.index(before: index)].isUppercase)
        }
        return String(tail[(start ?? tail.startIndex)...]).lowercased()
    }

    /// Redacts the number of every named value whose key is not loggable.
    /// A value in brackets is a list of readings and is redacted whatever
    /// its key. Matches are replaced from the last back, so the ranges of
    /// the earlier ones stay valid.
    nonisolated private static func redactUnlistedKeyValues(in line: String) -> String {
        guard let regex = compiledPattern(keyValuePattern) else { return line }
        let text = line as NSString
        let result = NSMutableString(string: line)
        let matches = regex.matches(in: line, options: [], range: NSRange(location: 0, length: text.length))
        for match in matches.reversed() {
            let key = text.substring(with: match.range(at: 1))
            let isList = text.substring(with: match.range).contains("[")
            guard isList || !loggableKeyWords.contains(lastKeyWord(key)) else { continue }
            result.replaceCharacters(in: match.range(at: 2), with: "<redacted>")
        }
        return result as String
    }

    /// Value chains: a further number joined to an already-redacted value by
    /// an arrow / comparator (e.g. "RMSSD 42.0→51.3" or "prior 55 → new 61").
    /// Loop until stable so 3+ link chains are fully covered.
    nonisolated private static func redactValueChains(in line: String) -> String {
        var out = line
        var previous = ""
        var guardCount = 0
        while previous != out && guardCount < 8 {
            previous = out
            out = replacing(out, valueChainPattern, with: "$1<redacted>")
            guardCount += 1
        }
        return out
    }

    /// Compiled redaction patterns, cached by source string.
    ///
    /// Two problems with compiling on every call:
    ///
    ///   1. **Silent failure.** A `try?` returning nil makes `replacing` hand back
    ///      the text unmodified, so a malformed pattern turns redaction OFF
    ///      with no signal at all. In a health app whose debug log is
    ///      user-exportable, that is the worst possible way for this to break —
    ///      it fails open. `RedactionPatternTests` compiles every pattern
    ///      this file uses and fails the build if one is malformed, and the
    ///      miss is logged at runtime instead of swallowed.
    ///   2. **Cost.** `redactValueChains` loops up to 8 times per line, and
    ///      every iteration would rebuild an `NSRegularExpression` from the same
    ///      string. Redaction runs on every log line.
    nonisolated private static let compiledPatterns =
        OSAllocatedUnfairLock<[String: NSRegularExpression]>(initialState: [:])

    /// What a compiled pattern is for, named in the log line when it fails
    /// to compile.
    enum PatternPurpose: String, Sendable {
        /// Log redaction: a failure leaves the log un-redacted.
        case redaction = "REDACTION PATTERN FAILED TO COMPILE — redaction is degraded"
        /// Rewriting text before it is spoken: a failure leaves it unrewritten.
        case speechText = "SPEECH TEXT PATTERN FAILED TO COMPILE — spoken text is not rewritten"
        /// Reading values the user stated: a failure reads none.
        case userValues = "USER VALUE PATTERN FAILED TO COMPILE — stated values are not read"
    }

    nonisolated static func compiledPattern(
        _ pattern: String,
        options: NSRegularExpression.Options = [],
        purpose: PatternPurpose = .redaction
    ) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        if let cached = compiledPatterns.withLock({ $0[key] }) { return cached }
        do {
            let regex = try NSRegularExpression(pattern: pattern, options: options)
            compiledPatterns.withLock { $0[key] = regex }
            return regex
        } catch {
            // Deliberately not silent: a pattern that fails to compile fails open.
            NSLog("[DebugLog] %@: %@ (%@)", purpose.rawValue, pattern, error.localizedDescription)
            return nil
        }
    }

    nonisolated private static func replacing(_ text: String, _ pattern: String, with template: String) -> String {
        guard let regex = compiledPattern(pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
