// The events a provider emits while streaming a response.

import Foundation

/// Discrete events a provider emits while streaming a response.
enum AIStreamEvent: Sendable {
    case textDelta(String)
    /// The model requested a tool call. `inputJSON` is the complete args
    /// object as a JSON string. Providers accumulate partial input deltas
    /// internally and emit this event only once per call, fully formed: a
    /// call whose arguments do not parse as a JSON object is never emitted,
    /// and the stream throws instead.
    case toolUse(id: String, name: String, inputJSON: String)
    /// Usage accounting. `cachedInputTokens` and `cacheCreationInputTokens`
    /// are provider-aware fields used for cache-hit telemetry:
    ///   • Anthropic: `cache_read_input_tokens` / `cache_creation_input_tokens`
    ///   • OpenAI: `prompt_tokens_details.cached_tokens` (creation not reported)
    ///   • DeepSeek: `prompt_cache_hit_tokens` / no creation reporting
    ///   • Gemini: cached count via implicit caching
    /// `inputTokens` is the uncached part only: providers whose prompt count
    /// includes the cached tokens (OpenAI, DeepSeek, Gemini) subtract them.
    /// Providers emit 0 for fields they don't report. Dispatch computes
    /// hit_ratio = cachedInputTokens / (inputTokens + cachedInputTokens
    /// + cacheCreationInputTokens), i.e. cached over total prompt
    /// processed, and warns on <0.8 at turn 2+ which is "our cache
    /// strategy broke." (The denominator must not be
    /// `inputTokens` alone — that produces >100% nonsense values.)
    case usage(
        inputTokens: Int,
        outputTokens: Int,
        cachedInputTokens: Int = 0,
        cacheCreationInputTokens: Int = 0
    )
    case done
}
