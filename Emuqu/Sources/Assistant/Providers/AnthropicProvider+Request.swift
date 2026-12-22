import Foundation

// MARK: - Request assembly + SSE
//
// The prompt-cache split, the tool declarations, the URLRequest, and the
// server-sent-events reader; everything here is mechanical shaping of what
// `stream` already decided.

extension AnthropicProvider {
    /// Anthropic prompt caching: mark the STABLE prefix as
    /// `ephemeral` so Anthropic caches it for ~5 minutes. Subsequent
    /// sends within that window pay ~10% of normal input-token cost
    /// for the cached portion.
    ///
    /// The clock (`nowSnapshot`) must not live inside the cached
    /// `systemPrompt`: that blows the cache
    /// prefix on every call (user's debug log: `cacheCreate=25814
    /// hit_ratio=0.00` repeated for every send). The composer
    /// splits its output around `cacheSplitMarker` — stable prefix
    /// before, variable suffix after. We carve them apart here and
    /// mark only the stable prefix as ephemeral.
    ///
    /// Anthropic's cache prefix runs tools → system → messages, so nothing
    /// in the system role can disturb the 1h tools cache, but every system
    /// block AFTER the stable breakpoint is part of the prefix for any later
    /// breakpoint (conversation history). The variable suffix is not static:
    /// the composer puts the clock (per minute), today's training load, the
    /// live-workout marker and pending hallucination corrections there, so
    /// it changes at least every minute and a history breakpoint behind it
    /// rarely hits.
    ///
    /// `contextRendered` is kept out of the system role for that reason:
    /// `spliceLiveState` moves it into the tail of the last user message as
    /// a `<live_state>…</live_state>` envelope the system prompt tells the
    /// model to read first. The variable suffix stays in the system role,
    /// uncached, because it carries system-level guidance (corrections,
    /// the live-workout marker) as well as data.
    static func cacheAwareSystemBlocks(_ systemPrompt: String) -> [RequestBody.SystemBlock] {
        let split = ProviderHTTP.splitOnCacheMarker(systemPrompt)
        return makeSystemBlocks(stable: split.stable, variable: split.variable)
    }

    /// Cache the tool catalog with the 1-hour
    /// TTL beta. The catalog is the compact tool schema (read tools
    /// plus the allowed action tools); it changes only when the
    /// registry is rebuilt, so it is essentially stable for the
    /// lifetime of the process. 1h cache writes cost 2× the
    /// base input rate but amortize across all subsequent reads
    /// for the next 60 minutes — for a typical user with multi-
    /// turn coaching sessions, one write covers dozens of reads
    /// at ~10% input cost.
    ///
    /// Web search is one of `tools`, the app's own `web_search`, as for
    /// every other cloud model, so each query passes
    /// `WebSearchQueryScreen` before it is sent. Anthropic's server-side web
    /// search is not declared on a chat turn; it runs only in a request of
    /// its own that carries the screened query (`ClaudeWebSearchRelay`).
    ///
    /// A send with no tools (the summarizer, fact extraction, a voice
    /// interjection) gets no declarations at all.
    static func toolDeclarations(for tools: [ToolSpec]) -> [RequestBody.ToolDecl]? {
        var combined: [RequestBody.ToolDecl] = tools.map { tool in
            .custom(name: tool.name, description: tool.description, schema: tool.inputSchema, cache: nil)
        }
        guard let last = combined.last else { return nil }
        combined[combined.count - 1] = cacheTagged(last)
        return combined
    }

    /// Cache breakpoint goes on the LAST element so everything before it
    /// caches as one prefix.
    static func cacheTagged(_ decl: RequestBody.ToolDecl) -> RequestBody.ToolDecl {
        let cache = RequestBody.SystemBlock.CacheControl(type: "ephemeral", ttl: "1h")
        switch decl {
        case let .custom(name, description, schema, _):
            return .custom(name: name, description: description, schema: schema, cache: cache)
        }
    }

    /// The streaming POST for one Messages call, built by
    /// `ProviderHTTP.streamRequest` with Anthropic's key and version headers.
    /// The `anthropic-beta` header opts into the 1-hour
    /// cache TTL. The tool catalog's `cache_control` sets `ttl: "1h"`; without
    /// this header Anthropic falls back to the default 5-minute TTL, which
    /// still works but loses the longer amortization window.
    ///
    /// The body's sorted keys keep it byte-stable across turns — any
    /// non-determinism here blows Anthropic's prompt cache and every turn pays
    /// full input-token inference cost.
    static func makeRequest(url: URL, apiKey: String, body: RequestBody) throws -> URLRequest {
        try ProviderHTTP.streamRequest(url: url, body: body, headers: requestHeaders(apiKey: apiKey))
    }

    /// The Messages API's address, for a chat turn and for a web search run
    /// with the user's Claude key (`ClaudeWebSearchRelay`).
    static let messagesEndpoint = "https://api.anthropic.com/v1/messages"

    /// Anthropic's key and version headers, on every request sent with the
    /// user's Claude key.
    static func requestHeaders(apiKey: String) -> [String: String] {
        [
            "x-api-key": apiKey,
            "anthropic-version": "2023-06-01",
            "anthropic-beta": "extended-cache-ttl-2025-04-11"
        ]
    }

    /// SSE parsing — anthropic emits "event: <type>" then "data: <json>" pairs.
    /// Tool-use blocks arrive as:
    ///   content_block_start { index, content_block: { type:"tool_use", id, name }}
    ///   content_block_delta { index, delta: { type:"input_json_delta", partial_json } } x N
    ///   content_block_stop { index }
    /// We track open blocks by index and emit .toolUse on stop. A stream that
    /// ends before `message_stop` was cut: it is reported as a dropped
    /// connection, not delivered as a complete reply. A cancelled task whose
    /// sequence ended cleanly throws `CancellationError` first, so Stop
    /// reads as cancellation.
    ///
    /// A reply that fails after `message_start` still records the usage that
    /// event carried, so tokens billed for a reply that never completed are
    /// not lost from the telemetry: `flushUsage` runs on every exit, and
    /// records nothing again once `message_delta` or `message_stop` has.
    ///
    /// Only `data:` payloads are parsed; comment lines (`:` keep-alives) are
    /// skipped. Takes the line sequence rather than the URL session's bytes
    /// so tests can feed it a reply.
    static func consumeSSE<Lines: AsyncSequence>(
        _ lines: Lines,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws where Lines.Element == String {
        var state = StreamState()
        defer { flushUsage(&state, final: nil, to: continuation) }
        for try await event in SSEEvents(lines) {
            try handle(eventName: event.name, data: Data(event.data.utf8), state: &state, continuation: continuation)
        }
        try Task.checkCancellation()
        guard state.messageStopped else { throw URLError(.networkConnectionLost) }
    }
}
