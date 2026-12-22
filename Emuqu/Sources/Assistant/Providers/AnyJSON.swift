import Foundation

/// Tiny encodable wrapper so a provider can re-encode an already-decoded JSON
/// object dictionary (from the model's tool-call arguments string) without
/// losing structure. Handles strings, numbers, bools, arrays, and nested
/// dicts — everything `JSONSerialization` can hand back — and emits them via
/// Codable so `JSONEncoder`'s `.sortedKeys` handles nested dicts uniformly.
/// Shared by the Anthropic and Gemini request bodies.
struct AnyJSON: Encodable {
    let value: Any
    init(_ value: Any) { self.value = value }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        // First: `JSONSerialization` hands `true` back as an NSNumber, which
        // `as Int` also accepts, so a bool would replay as `1`.
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): try c.encode(n.boolValue)
        case let s as String: try c.encode(s)
        case let i as Int: try c.encode(i)
        case let d as Double: try c.encode(d)
        case let b as Bool: try c.encode(b)
        case let arr as [Any]: try c.encode(arr.map(AnyJSON.init))
        case let dict as [String: Any]:
            try c.encode(dict.mapValues(AnyJSON.init))
        case is NSNull: try c.encodeNil()
        default: try c.encodeNil()
        }
    }
}
