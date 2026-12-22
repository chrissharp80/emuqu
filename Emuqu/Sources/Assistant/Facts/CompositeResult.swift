// The one record shape every composite returns: present children, missing
// children and a partialData status.

import CryptoKit
import Foundation
import os

/// Standard shape for a composite that aggregates multiple children and
/// may have partial failures, so the model parses one consistent
/// envelope across every composite, not N bespoke shapes.
enum CompositeResult {
    /// Build a composite's record keyed by child: `present` lists each
    /// resolved child as `{key, value}` and `missing` lists each absent
    /// one as `{key, reason, detail?}`. When any child is missing the
    /// record also carries `status: "partialData"`, so the model sees both
    /// what resolved and what didn't.
    /// How a bundle built by `recordFromChildren` reads, for the descriptions
    /// of the lookups that return one.
    static let bundleShapeSentence = "Returned as present (each part's key and value), missing (each absent part's key, reason and detail) and status 'partialData' when a part is missing."

    static func recordFromChildren(
        _ children: [(key: String, value: FactValue)]
    ) -> FactValue {
        var present: [FactValue] = []
        var missing: [FactValue] = []
        for (key, val) in children {
            if case .missing(let reason, let detail) = val {
                missing.append(.record(missingItem(key: key, reason: reason, detail: detail)))
            } else {
                present.append(.record(["key": .string(key), "value": val]))
            }
        }
        var record: [String: FactValue] = ["present": .list(present), "missing": .list(missing)]
        if !missing.isEmpty { record["status"] = .string("partialData") }
        return .record(record)
    }

    /// One entry in the `missing` list: the child key, why it's absent, and
    /// the resolver's detail when it gave one.
    private static func missingItem(
        key: String,
        reason: MissingReason,
        detail: String?
    ) -> [String: FactValue] {
        var item: [String: FactValue] = ["key": .string(key), "reason": .string(reason.rawValue)]
        if let detail { item["detail"] = .string(detail) }
        return item
    }
}
