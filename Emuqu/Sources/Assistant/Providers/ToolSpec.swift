// The tool schema presented to a model.

import Foundation

/// Declarative tool schema presented to the model. One per FactEntry in the
/// Fact Catalog. Serialised deterministically (sorted by name, stable keys)
/// before being sent so the provider's prompt cache hits every turn.
struct ToolSpec: Hashable, Codable, Sendable {
    let name: String              // Tool name, e.g. "session_by_date"
    let description: String       // Human-readable; the model reads this
    let inputSchema: InputSchema

    struct InputSchema: Hashable, Codable {
        let type: String // always "object" for top-level
        let properties: [String: Property]
        let required: [String]

        init(properties: [String: Property] = [:], required: [String] = []) {
            type = "object"
            self.properties = properties
            self.required = required
        }
    }

    struct Property: Hashable, Codable {
        let type: String        // "string", "integer", "number", "boolean"
        let description: String
    }
}
