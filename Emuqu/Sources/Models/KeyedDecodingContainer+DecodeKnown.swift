// Lenient decoding of String-backed enums: a case a newer build wrote reads as
// a fallback instead of failing the payload.

import Foundation
import UIKit

extension KeyedDecodingContainer {
    /// A `String`-backed enum, with a case this build does not know (written
    /// by a newer build) read as `unknown` instead of failing the whole
    /// payload. A missing key or a non-string value still throws, as
    /// `decode` does.
    func decodeKnown<T: RawRepresentable>(_ type: T.Type, forKey key: Key, unknown: T) throws -> T where T.RawValue == String {
        T(rawValue: try decode(String.self, forKey: key)) ?? unknown
    }

    /// `decodeKnown` for an optional field: nil when the key is absent.
    func decodeKnownIfPresent<T: RawRepresentable>(_ type: T.Type, forKey key: Key, unknown: T) throws -> T? where T.RawValue == String {
        try decodeIfPresent(String.self, forKey: key).map { T(rawValue: $0) ?? unknown }
    }

    /// Whether the key holds a string that is not a case of `T`.
    func holdsUnknownCase<T: RawRepresentable>(_ type: T.Type, forKey key: Key) throws -> Bool where T.RawValue == String {
        guard let raw = try decodeIfPresent(String.self, forKey: key) else { return false }
        return T(rawValue: raw) == nil
    }
}
