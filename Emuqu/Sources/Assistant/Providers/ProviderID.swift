// The identity of each AI provider the app can route a turn to.

import Foundation

enum ProviderID: String, Codable, CaseIterable, Identifiable {
    case apple
    case anthropic
    case openai
    case gemini
    case grok
    case deepseek

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .apple: "Apple Intelligence"
        case .anthropic: "Claude"
        case .openai: "ChatGPT"
        case .gemini: "Gemini"
        case .grok: "Grok"
        case .deepseek: "DeepSeek"
        }
    }

    /// A model's name to show beside this provider's, or nil when it would
    /// only repeat it: Apple's one model is called "Apple Intelligence" too,
    /// and a label reading "Apple Intelligence · Apple Intelligence" says
    /// nothing twice. The Flo badge and the chat footer both read it.
    func distinctModelName(_ modelName: String) -> String? {
        modelName.isEmpty || modelName == displayName ? nil : modelName
    }

    /// SF Symbol name suitable for a provider chip
    var symbolName: String {
        switch self {
        case .apple: "iphone"
        case .anthropic: "sparkles"
        case .openai: "circle.dashed"
        case .gemini: "diamond"
        case .grok: "x.circle"
        case .deepseek: "fish"
        }
    }

    /// Human-readable vendor for disclaimer/privacy text
    var vendorName: String {
        switch self {
        case .apple: "Apple"
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .gemini: "Google"
        case .grok: "xAI"
        case .deepseek: "DeepSeek"
        }
    }

    /// Privacy-policy URL surfaced in the disclaimer sheet
    var privacyPolicyURL: URL? {
        switch self {
        case .apple: URL(string: "https://www.apple.com/legal/privacy/")
        case .anthropic: URL(string: "https://www.anthropic.com/legal/privacy")
        case .openai: URL(string: "https://openai.com/policies/privacy-policy")
        case .gemini: URL(string: "https://policies.google.com/privacy")
        case .grok: URL(string: "https://x.ai/legal/privacy-policy")
        case .deepseek: URL(string: "https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html")
        }
    }

    /// What the vendor's terms let it do with what the app sends it, as
    /// `ProviderConsentSheet.dataUseNotes` states them. A new provider must
    /// choose one here.
    var dataUse: ProviderDataUse {
        switch self {
        case .apple, .anthropic, .openai, .grok: .notUsedForTraining
        case .gemini, .deepseek: .mayTrainModels
        }
    }
}
