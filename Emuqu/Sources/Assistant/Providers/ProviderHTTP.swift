// The HTTP plumbing the cloud streamers share.

import Foundation

/// What the three cloud streamers (Anthropic, Gemini and the
/// OpenAI-compatible one) do identically: the URL session, building and
/// opening the streaming request (`ProviderStream.swift`), draining an error
/// body, reading a vendor's JSON error envelope, mapping a status to the
/// error the chat shows, and splitting the composed prompt around the cache
/// marker. One copy, so a fix to any of them reaches every provider.
enum ProviderHTTP {
    /// Dedicated URLSession for AI streaming requests
    /// that survives the brief network blips you get on cellular
    /// while walking. `URLSession.shared` uses iOS defaults which
    /// fail a request the moment the radio drops, and tower handoffs
    /// during a walk are a common cause.
    ///
    /// Config choices:
    ///   • `waitsForConnectivity = true` — iOS holds the request and
    ///     retries transparently when connectivity returns, up to
    ///     `timeoutIntervalForResource`. A 5-second tower handoff
    ///     stops looking like a failure to the caller.
    ///   • `timeoutIntervalForRequest = 30` — fail fast on the
    ///     initial connect (so the fallback provider chain kicks
    ///     in before the user gives up). The wait-for-connectivity
    ///     path is the long-tail handler; this is the short-tail.
    ///   • `timeoutIntervalForResource = 180` — caps streaming
    ///     response time at 3 min. Long enough for a verbose
    ///     reasoning turn, short enough that a wedged stream
    ///     surfaces as an error eventually.
    ///   • `allowsCellularAccess = true`, `allowsConstrainedNetworkAccess = true`
    ///     — explicit (also the defaults) so iOS knows we want the
    ///     request on a metered or constrained link rather than
    ///     pretending we're offline.
    ///   • `httpMaximumConnectionsPerHost = 4` — small ceiling
    ///     keeps the session from holding extra connections open
    ///     while idle, but high enough that overlapping tool-use
    ///     turns don't queue.
    /// `URLSession` is `Sendable`, so no isolation annotation is needed.
    ///   • ephemeral, with no URL cache: health data rides in every
    ///     request and reply, so no cookie, credential or response is
    ///     written to disk outside the app's sealed stores.
    static let streamSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.allowsCellularAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// The first 4 KB of a failed response's body, for diagnostics.
    static func errorBody(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        var collected = Data()
        for try await byte in bytes {
            collected.append(byte)
            if collected.count >= 4096 { break }
        }
        return collected
    }

    /// The most characters of a raw error body the chat shows when the body
    /// carries no readable `error.message`: enough for a vendor's sentence,
    /// short of a wall of HTML or JSON.
    static let errorExcerptLength = 300

    /// Pulls `error.message` out of a vendor's JSON error envelope
    /// (`{"error":{"message":"..."}}`, the shape Anthropic, Gemini, OpenAI,
    /// xAI and DeepSeek all send) so the banner shows one readable sentence
    /// instead of raw JSON. Redacted: a provider can echo part of the
    /// request, key included, back in it.
    static func errorMessage(from data: Data) -> String? {
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: data) } catch { return nil }
        guard let json = object as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String, !message.isEmpty
        else { return nil }
        return redactAPIKeys(message)
    }

    /// A provider's own reading of a failed reply, given the status, the raw
    /// body and the body as redacted text. Nil leaves the failure to
    /// `statusError`.
    typealias StatusOverride = (_ status: Int, _ body: Data, _ text: String) -> AIProviderError?

    /// The error a non-2xx reply becomes, for every cloud provider. A credit
    /// failure is checked first: vendors send an empty account as 402, 429
    /// `insufficient_quota`, or 400/403 about credits, and none of those is
    /// a rate limit or a bad key. Then `override` gets the provider-specific
    /// statuses (Gemini's bad key on 400, OpenAI's 400 envelope), and
    /// anything it leaves maps through `statusError`, with the envelope's
    /// message or the first `errorExcerptLength` characters of the body.
    static func statusFailure(
        _ status: Int,
        body: Data,
        provider: ProviderID,
        override: StatusOverride = { _, _, _ in nil }
    ) -> AIProviderError {
        let text = redactAPIKeys(String(data: body, encoding: .utf8) ?? "")
        if ProviderAccountReply.isCreditExhausted(status: status, body: text) { return .outOfCredit(provider) }
        if let specific = override(status, body, text) { return specific }
        return statusError(
            status,
            message: errorMessage(from: body) ?? String(text.prefix(errorExcerptLength)),
            overloaded: overloadedMessage(for: provider)
        )
    }

    /// Maps an HTTP failure to the error the chat banner shows. 5xx are
    /// transient on the vendor's side, so the user gets `overloaded` (a plain
    /// "try again") instead of a status dump.
    static func statusError(_ status: Int, message: String, overloaded: @autoclosure () -> String) -> AIProviderError {
        switch status {
        case 401, 403: return .authFailed
        case 429: return .rateLimited
        case 404: return .modelUnavailable(message)
        case 500...599: return .modelUnavailable(overloaded())
        default: return .invalidResponse("HTTP \(status): \(message)")
        }
    }

    /// The "try again" text for a provider whose servers are overloaded or
    /// failing (HTTP 5xx, or the same condition reported mid-stream).
    static func overloadedMessage(for provider: ProviderID) -> String {
        let bundle = LanguageManager.appBundle
        return switch provider {
        case .anthropic: String(localized: "Anthropic is overloaded right now. Try again in a moment.", bundle: bundle)
        case .gemini: String(localized: "Gemini is overloaded right now. Try again in a moment.", bundle: bundle)
        case .apple, .openai, .grok, .deepseek:
            String(localized: "\(provider.displayName) is overloaded right now. Try again in a moment.", bundle: bundle)
        }
    }

    /// Error `type`s a vendor sends in a mid-stream error object for a
    /// failure on its own side: OpenAI's `server_error`, Anthropic's
    /// `overloaded_error` (HTTP 529) and `api_error` (HTTP 500).
    private static let serverFailureTypes: Set<String> = ["server_error", "overloaded_error", "api_error"]

    /// An `{"error":{...}}` object that arrives in the stream after a 200
    /// (OpenAI-compatible and Gemini send it as a chunk, Anthropic as an
    /// `error` event), as the error the chat layer acts on. Nil for an
    /// ordinary chunk.
    ///
    /// A failure on the vendor's side maps as `statusError` maps a 5xx, so
    /// the same condition reads the same before and after the stream
    /// opened: a numeric `code` of 500–599 (Gemini's envelope) or a type in
    /// `serverFailureTypes` becomes `.modelUnavailable(overloadedMessage)`.
    /// Anything else is `.invalidResponse` with the vendor's message.
    static func streamFailure(in json: [String: Any], provider: ProviderID) -> AIProviderError? {
        guard let error = json["error"] as? [String: Any] else { return nil }
        let serverCode = (error["code"] as? Int).map { (500...599).contains($0) } ?? false
        let serverType = (error["type"] as? String).map { serverFailureTypes.contains($0) } ?? false
        if serverCode || serverType { return .modelUnavailable(overloadedMessage(for: provider)) }
        let message = error["message"] as? String ?? "stream error"
        return .invalidResponse(redactAPIKeys(message))
    }

    /// One SSE `data:` payload as a JSON object. A payload that is not JSON,
    /// or is JSON but not an object, means the stream is broken: it becomes
    /// an `AIProviderError` the chat layer can fall back from, never a
    /// skipped event, because a skipped event can drop text or a tool call
    /// from the middle of a reply.
    static func eventObject(_ data: Data, provider: ProviderID) throws -> [String: Any] {
        let malformed = AIProviderError.invalidResponse("malformed \(provider.vendorName) stream event")
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw malformed
        }
        guard let json = object as? [String: Any] else { throw malformed }
        return json
    }

    /// True when `text` parses as a JSON object: a tool call's arguments in
    /// full, not a fragment the stream cut short.
    static func isJSONObject(_ text: String) -> Bool {
        do {
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any]
        } catch {
            return false
        }
    }

    /// The composed prompt cut at `AssistantSystemPrompt.Composed.cacheSplitMarker`:
    /// the cacheable stable prefix and the per-send variable suffix (empty
    /// when the prompt carries no marker).
    static func splitOnCacheMarker(_ systemPrompt: String) -> (stable: String, variable: String) {
        let marker = AssistantSystemPrompt.Composed.cacheSplitMarker
        let parts = systemPrompt.components(separatedBy: marker)
        let variable = parts.count > 1 ? parts.dropFirst().joined(separator: marker) : ""
        return (parts.first ?? systemPrompt, variable)
    }

    /// The `<live_state>` envelope spliced into the last user message, or an
    /// empty string when neither half has content.
    ///
    /// For tool-mode calls (cloud providers) `contextRendered` is already
    /// empty (see AssistantViewModel.dispatch), so this just carries the
    /// variable suffix when there is one.
    static func liveStateEnvelope(variableSystem: String, contextRendered: String) -> String {
        let body = [variableSystem, contextRendered].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return body.isEmpty ? "" : "\n\n<live_state>\n\(body)\n</live_state>"
    }
}
