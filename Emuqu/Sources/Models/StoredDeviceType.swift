// A device type as stored, decoding a type this build does not know.

import Foundation
import UIKit

/// A strap type as stored in a recording's provenance. A raw value this
/// build does not know decodes as nil instead of failing the session, and
/// `HRVSession` then reads the payload as newer (`payloadSchemaVersion`), so
/// it is not re-saved over.
struct StoredDeviceType: Codable, Equatable {
    let type: PolarDeviceType?

    init(_ type: PolarDeviceType) {
        self.type = type
    }

    init(from decoder: Decoder) throws {
        type = try PolarDeviceType(rawValue: decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        guard let type else { return try container.encodeNil() }
        try container.encode(type.rawValue)
    }
}
