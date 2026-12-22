// The tool list sent to the provider, built from the catalog: tool names,
// input schemas, the catalog hash and catalog search.

import CryptoKit
import Foundation
import os

@MainActor
extension FactResolverRegistry {
    /// Emit a deterministic `[ToolSpec]` for the provider tool-use API. One
    /// tool per FactEntry. Sorted by tool name so the serialised payload is
    /// byte-identical turn-to-turn — the prompt cache hinges on this.
    ///
    /// Tool name = the catalog key with dots replaced by underscores, and any
    /// `($param)` stripped (the placeholder becomes a named argument on the
    /// tool instead). For example:
    ///   `user.profile.max_hr`               → tool `user_profile_max_hr`, no args.
    ///   `session.by_date($date)`            → tool `session_by_date(date)`.
    ///   `walks.hardest($period)`            → tool `walks_hardest(period)`.
    ///
    /// Availability filter: entries the user has no data for are dropped
    /// before the model ever sees them. Closes the "ask-miss-pivot" round-trip
    /// loop for facts that can be known-absent at schema-build time (empty
    /// archive, feature disabled, sensor never calibrated, etc.).
    /// See docs/FLO_ARCHITECTURE.md §6.
    func toolSchema() -> [ToolSpec] {
        namespaces
            .flatMap(\.entries)
            .filter { $0.currentAvailability.hasData }
            .map(Self.toolSpec(for:))
            .sorted { $0.name < $1.name }
    }

    /// Every catalog entry whose key or description shares a term with
    /// `query`, best match first. Availability is not applied: a fact with
    /// no data yet is still the right answer to "where would that be?",
    /// and reading it says what is missing.
    func entries(matching query: String, limit: Int) -> [FactEntry] {
        let entries = namespaces.flatMap(\.entries)
        let byName = Dictionary(entries.map { ($0.display, $0) }, uniquingKeysWith: { first, _ in first })
        let documents = entries.map { entry in
            ToolSpec(name: entry.display, description: entry.entryDescription, inputSchema: ToolSpec.InputSchema())
        }
        return ToolRetriever.search(query, in: documents, limit: limit).compactMap { byName[$0.name] }
    }

    /// SHA256 of the deterministically-serialised tool schema. Stable
    /// across turns unless the catalog content genuinely changed
    /// (new entry, description edit, availability flip). Used by the
    /// debug-build byte-identity assertion in `PromptEnvelopeAdapter`
    /// and logged with every request for cache-drift diagnostics.
    ///
    /// Note this DOES change when availability flips a validRange month
    /// boundary (because the parameter description inlines "January 2026"
    /// → "February 2026"). That's expected — at most once
    /// per entry per month.
    func catalogHash() -> String {
        let specs = toolSchema()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = attempt("factCatalog.specs.encode", { try encoder.encode(specs) }) else { return "unknown" }
        return FactResolverRegistry.sha256Hex(data)
    }

    /// SHA256 → lowercase hex, through CryptoKit. Used for catalog
    /// versioning + byte-identity checks; the wrapper lives here so we don't
    /// drag the import into every caller.
    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func toolName(for entry: FactEntry) -> String {
        switch entry {
        case .fixed(let key, _, _, _, _):
            return key.replacingOccurrences(of: ".", with: "_")
        case .parameterized(let pattern, _, _, _, _):
            // Strip the `($param)` section entirely; parameter moves to args.
            let stripped = stripPlaceholder(from: pattern)
            return stripped.replacingOccurrences(of: ".", with: "_")
        case .composite(let key, _, _, _, _, _):
            let stripped = key.contains("(") ? stripPlaceholder(from: key) : key
            return stripped.replacingOccurrences(of: ".", with: "_")
        case .action(let key, _, _, _, _, _):
            return key.replacingOccurrences(of: ".", with: "_")
        }
    }

    private static func toolSpec(for entry: FactEntry) -> ToolSpec {
        let name = toolName(for: entry)
        switch entry {
        case .fixed(_, let description, _, _, _):
            return ToolSpec(name: name, description: description, inputSchema: ToolSpec.InputSchema())
        case .parameterized(let pattern, let example, let description, let availability, _):
            return parameterizedSpec(
                name: name, pattern: pattern, example: example,
                description: description, availability: availability())
        case .composite(let key, let description, _, _, let availability, _):
            return compositeSpec(name: name, key: key, description: description, availability: availability)
        case .action(_, let description, let params, _, _, _):
            return actionSpec(name: name, description: description, params: params)
        }
    }

    /// Literal composite → no input schema. A parameterised composite uses the
    /// same spec shape as a parameterised atomic, falling back to the
    /// placeholder name for the example since composites don't declare a
    /// `paramExample` like atomics do.
    private static func compositeSpec(
        name: String,
        key: String,
        description: String,
        availability: () -> Availability
    ) -> ToolSpec {
        guard key.contains("(") else {
            return ToolSpec(name: name, description: description, inputSchema: ToolSpec.InputSchema())
        }
        return parameterizedSpec(
            name: name, pattern: key, example: placeholderName(in: key) ?? "value",
            description: description, availability: availability())
    }

    /// Build a multi-property input schema from the action's parameter list.
    /// Every property is `string` type — the model encodes numeric / boolean
    /// values as strings and the resolver coerces. Keeps the parser tiny and
    /// matches what the existing single-string parameterised path does.
    private static func actionSpec(
        name: String,
        description: String,
        params: [ActionParam]
    ) -> ToolSpec {
        var props: [String: ToolSpec.Property] = [:]
        var required: [String] = []
        for p in params {
            props[p.name] = ToolSpec.Property(type: "string", description: p.description)
            if p.required { required.append(p.name) }
        }
        return ToolSpec(
            name: name,
            description: description,
            inputSchema: ToolSpec.InputSchema(
                properties: props,
                required: required.sorted() // deterministic for cache stability
            )
        )
    }

    /// Shared spec-builder for both parameterised atomics and
    /// parameterised composites. Emits a single required string parameter
    /// with the availability's validRange inlined into its description.
    private static func parameterizedSpec(
        name: String,
        pattern: String,
        example: String,
        description: String,
        availability: Availability
    ) -> ToolSpec {
        guard let param = placeholderName(in: pattern) else {
            return ToolSpec(name: name, description: description, inputSchema: ToolSpec.InputSchema())
        }
        let prop = ToolSpec.Property(
            type: "string",
            description: paramDescription(example: example, availability: availability)
        )
        return ToolSpec(
            name: name,
            description: description,
            inputSchema: ToolSpec.InputSchema(properties: [param: prop], required: [param])
        )
    }

    /// Inline the availability's validRange into the parameter's
    /// description so the model sees the valid span without having
    /// to try and miss. Month-granularity start only (privacy +
    /// cache-stability) — no rolling end date.
    private static func paramDescription(example: String, availability: Availability) -> String {
        var out = "Example: \(example)"
        guard let range = availability.validRange else { return out }
        let formatter = DateFormatter()
        formatter.dateFormat = "LLLL yyyy" // e.g. "January 2026"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        out += ". Data available as early as \(formatter.string(from: range.lowerBound)); do not request earlier dates."
        return out
    }

    /// Given "session.by_date($date)" returns "date".
    static func placeholderName(in pattern: String) -> String? {
        guard let open = pattern.firstIndex(of: "("),
              let close = pattern.firstIndex(of: ")"),
              open < close
        else { return nil }
        let inner = pattern[pattern.index(after: open) ..< close]
        guard inner.first == "$" else { return nil }
        return String(inner.dropFirst())
    }

    /// Given "session.by_date($date)" returns "session.by_date".
    private static func stripPlaceholder(from pattern: String) -> String {
        guard let open = pattern.firstIndex(of: "("),
              let close = pattern.firstIndex(of: ")"),
              open < close
        else { return pattern }
        return String(pattern[..<open]) + String(pattern[pattern.index(after: close)...])
    }
}
