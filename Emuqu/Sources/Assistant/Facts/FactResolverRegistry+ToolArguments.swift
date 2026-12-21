// Reading a tool call's JSON arguments: the args object (forgiving a stray
// brace), string coercion, and the single placeholder argument.

import CryptoKit
import Foundation
import os

@MainActor
extension FactResolverRegistry {
    /// Parse an action's `argsJSON` into a `[String: String]` keyed by the
    /// declared parameter names (`stringArgs(fromJSON:)`'s coercion).
    /// Unknown keys are ignored — only declared parameters survive.
    static func parseActionArgs(_ json: String, expecting params: [ActionParam]) -> [String: String] {
        let declared = Set(params.map(\.name))
        return stringArgs(fromJSON: json).filter { declared.contains($0.key) }
    }

    /// A JSON args object as `[String: String]`, the shape actions and the
    /// compact tools parse. Strings pass through; booleans become
    /// "true"/"false"; numbers their string form; other values are dropped.
    /// Arguments that are no object at all read as none here; the tool
    /// router has already returned such a call to the model as an error
    /// (`CompactToolRouter.argumentRefusal`).
    static func stringArgs(fromJSON json: String) -> [String: String] {
        argumentObject(fromJSON: json)?.compactMapValues(argumentString) ?? [:]
    }

    /// The arguments object of a call: the whole text, or, when that is not
    /// a JSON object, its first complete `{...}`. A model sometimes closes
    /// an object twice or runs on after it (`{"kind":"note",...}}`), and
    /// dropping the whole call over a stray brace loses arguments it got
    /// right. Nil when the text holds no object.
    nonisolated static func argumentObject(fromJSON json: String) -> [String: Any]? {
        jsonObject(json) ?? firstObject(in: json).flatMap(jsonObject)
    }

    /// `text` as a JSON object, or nil when it is not one as a whole.
    nonisolated private static func jsonObject(_ text: String) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        } catch {
            return nil // not JSON as a whole: the caller tries its first object, then refuses the call
        }
    }

    /// The first balanced `{...}` in `text`, braces inside strings ignored.
    nonisolated static func firstObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var scanner = BraceScanner()
        var index = start
        while index < text.endIndex {
            if scanner.closesObject(text[index]) { return String(text[start...index]) }
            index = text.index(after: index)
        }
        return nil
    }

    /// Tracks brace depth through JSON text, skipping string contents.
    private struct BraceScanner {
        private var depth = 0
        private var inString = false
        private var escaped = false

        /// Feeds one character; true when it closes the outermost object.
        mutating func closesObject(_ character: Character) -> Bool {
            if escaped { escaped = false; return false }
            if inString {
                if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                return false
            }
            switch character {
            case "\"": inString = true
            case "{": depth += 1
            case "}": depth -= 1; return depth == 0
            default: break
            }
            return false
        }
    }

    /// One JSON value as an argument string. The boolean check comes first:
    /// `JSONSerialization` hands `true` back as an NSNumber, which `as? Int`
    /// also accepts, so it would otherwise arrive as "1".
    private static func argumentString(_ value: Any) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        if let n = value as? Int { return String(n) }
        if let d = value as? Double { return String(d) }
        return nil
    }

    /// Extract a single string value from a JSON object like `{"date":"yyyy-mm-dd"}`.
    /// Kept deliberately small — we don't need a general parser; all catalog
    /// params are single-string for now.
    static func parseSingleStringArg(_ json: String, key: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let s = obj[key] as? String { return s }
        if let n = obj[key] as? Int { return String(n) }
        if let d = obj[key] as? Double { return String(d) }
        return nil
    }
}
