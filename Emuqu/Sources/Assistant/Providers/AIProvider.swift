import Foundation

// MARK: - Provider protocol

/// One backend that can produce an assistant response.
///
/// Implementations: `AppleFoundationProvider`, `AnthropicProvider`,
/// `OpenAIProvider`, `GeminiProvider`, `GrokProvider`, `DeepSeekProvider`.
/// All six are interchangeable from
/// the chat layer's perspective — switch the active provider and the
/// conversation continues seamlessly.
protocol AIProvider {
    var id: ProviderID { get }
    var availableModels: [ModelOption] { get }
    var requiresKey: Bool { get }

    /// True when this provider is callable right now (key present, OS supports it).
    var isAvailable: Bool { get }

    /// Optional cap on how many tool schemas this provider's API will accept
    /// in a single call. nil = no cap. Grok 4.1 Fast (and some other xAI
    /// models) error 400 with "Maximum tools limit reached" past 200. A
    /// list over the cap keeps its first entries
    /// (`AssistantViewModel.trimTools`).
    var maxToolSchemaCount: Int? { get }

    /// Stream a response. The provider receives:
    ///   - `messages`: the full conversation so far (alternating user/assistant)
    ///   - `model`: which of `availableModels` to use
    ///   - `contextRendered`: pre-rendered `AssistantContext` text (compact for
    ///     Apple, full for paid models — caller chooses)
    ///   - `systemPrompt`: persona/guardrails text (without context appended)
    ///   - `tools`: optional tool catalog. When non-empty, the model may emit
    ///     `.toolUse` events instead of (or in addition to) `.textDelta`.
    ///     Providers that don't support tool use should ignore this and
    ///     stream text as usual.
    ///   - `toolRounds`: prior tool-use rounds in THIS turn chain. Each
    ///     INNER array is one round the model ran (possibly with multiple
    ///     parallel tool calls batched together); each OUTER element is
    ///     one full back-and-forth (assistant emits N tool_uses → we
    ///     resolve → one user message with N tool_results). Providers
    ///     format these into their message history for the continuation.
    ///
    /// The returned stream emits `.textDelta` or `.toolUse` chunks as they
    /// arrive, then optionally a `.usage` event, then `.done` (or throws).
    /// A cloud provider yields `.done` only after the vendor's own end-of-reply
    /// signal; a stream that closes without one was cut and throws
    /// `URLError(.networkConnectionLost)`, which `ProviderStream` turns into
    /// `.network`. A reply cut at the token cap ends with a "…" text delta,
    /// and a safety stop throws `AIProviderError.blockedReply`.
    func send(
        messages: [ChatTurn],
        model: ModelOption,
        contextRendered: String,
        systemPrompt: String,
        tools: [ToolSpec],
        toolRounds: [[ToolExchange]]
    ) -> AsyncThrowingStream<AIStreamEvent, Error>
}

/// A cloud provider that runs on the user's own API key: it always needs a
/// key, it is callable once one is stored for its `id`, and its catalog is
/// the type's `models`.
protocol KeyedCloudProvider: AIProvider {
    /// The models this provider offers, in picker order.
    static var models: [ModelOption] { get }
    /// The key store and settings this provider reads.
    var services: AIProviderServices { get }
}

extension KeyedCloudProvider {
    var availableModels: [ModelOption] {
        Self.models
    }

    var requiresKey: Bool {
        true
    }

    var isAvailable: Bool {
        services.apiKeyStore.hasKey(for: id)
    }
}

extension AIProvider {
    /// Default: no cap. Concrete providers override when the API rejects
    /// large tool catalogs.
    var maxToolSchemaCount: Int? { nil }

    /// Tool-less send for callers that need no tools (summarizer, auto-fact
    /// extractor): forwards with empty tools/rounds. The main chat dispatch
    /// path uses the full signature with a populated tool catalog.
    func send(
        messages: [ChatTurn],
        model: ModelOption,
        contextRendered: String,
        systemPrompt: String
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        send(
            messages: messages,
            model: model,
            contextRendered: contextRendered,
            systemPrompt: systemPrompt,
            tools: [],
            toolRounds: []
        )
    }
}
