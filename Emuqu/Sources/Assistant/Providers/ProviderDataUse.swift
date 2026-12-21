// What a vendor's terms let it do with what the app sends it.

import Foundation

/// What a vendor's terms let it do with what the app sends it.
enum ProviderDataUse: Sendable, Equatable {
    /// Kept on the device (Apple), or not used to train models under the
    /// vendor's API terms: Anthropic's commercial terms, OpenAI's API data
    /// policy (no training unless the user opts in), xAI's API terms (no
    /// training without permission).
    case notUsedForTraining
    /// May be used to train or improve the vendor's models: DeepSeek's
    /// privacy policy says it trains on what it receives, and Google trains
    /// on what an unpaid Gemini key sends, which the app cannot tell apart
    /// from a paid key.
    case mayTrainModels
}
