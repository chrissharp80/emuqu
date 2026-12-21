// One selectable model of a provider, with its context window and pricing.

import Foundation

/// One selectable model for a given provider.
/// Pricing is per million tokens; nil means free (e.g., Apple on-device).
struct ModelOption: Codable, Hashable, Identifiable, Sendable {
    let providerID: ProviderID
    let apiID: String
    let displayName: String
    let blurb: String // "Fast & cheap", "Best reasoning", etc.
    let contextWindow: Int // tokens
    let inputPricePerMTok: Decimal?
    let outputPricePerMTok: Decimal?
    let isDefault: Bool

    var id: String {
        "\(providerID.rawValue):\(apiID)"
    }
}
