import Foundation

/// A web search run by Anthropic with the user's Claude key, for a user who
/// has saved no Tavily key (`WebSearchService.Route.claude`).
///
/// The request carries the screened query (`ScreenedWebQuery`) and nothing
/// else: no system prompt, no chat history, no context, only an instruction
/// to search for that query once and say what the sources say, with
/// Anthropic's server-side `web_search_20250305` tool limited to one search.
/// So the query the app screened is all of the user's that reaches
/// Anthropic's search, whatever the chat holds. The tool is never declared
/// on a chat turn, where the model would write and run its own query before
/// the app could screen it.
///
/// Anthropic returns each page's text encrypted, for the model only, so a
/// result's content is what the reply quotes from it (`cited_text`, up to
/// 150 characters a citation). The reply's own sentences are left out: they
/// are the relay model's words, not the source's.
/// Checked against platform.claude.com/docs/en/agents-and-tools/tool-use/web-search-tool.
enum ClaudeWebSearchRelay {
    /// The cheapest Claude model the app lists (`AnthropicProvider.models`):
    /// it runs one search and repeats what the sources say, which needs no
    /// deeper reasoning, and every listed model can run the search tool.
    static var model: ModelOption? {
        AnthropicProvider.models.min { price($0) < price($1) }
    }

    /// A model's input price; a model with none sorts last.
    private static func price(_ model: ModelOption) -> Decimal {
        model.inputPricePerMTok ?? .greatestFiniteMagnitude
    }

    /// Room for a few short cited sentences; the citations are what is kept.
    static let maxTokens = 512

    /// The search tool's version and the one search each request may run.
    static let toolType = "web_search_20250305"
    static let maxSearches = 1

    /// The request's whole text: the instruction and the screened query.
    static func instruction(for query: ScreenedWebQuery) -> String {
        """
        Search the web once for exactly this query, without changing it: \(query.text)
        Then say in two or three short sentences what the sources found say, citing each source. Add nothing the sources don't say.
        """
    }

    /// The POST to the Messages API with Anthropic's headers
    /// (`AnthropicProvider.requestHeaders`). Anthropic takes an allowed or a
    /// blocked list, not both: a non-empty `allowedDomains` is sent alone,
    /// else `blockedDomains`.
    static func request(
        query: ScreenedWebQuery, allowedDomains: [String], blockedDomains: [String], apiKey: String
    ) throws -> URLRequest {
        guard let model = Self.model else { throw WebSearchService.SearchError.noRoute }
        guard let url = URL(string: AnthropicProvider.messagesEndpoint) else {
            throw WebSearchService.SearchError.network("malformed endpoint")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (field, value) in AnthropicProvider.requestHeaders(apiKey: apiKey) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(body(query: query, model: model.apiID, allowedDomains: allowedDomains, blockedDomains: blockedDomains))
        return request
    }

    /// The request body: the cheapest model, the instruction holding the
    /// screened query as the one user message, and the search tool with at
    /// most one domain list.
    static func body(query: ScreenedWebQuery, model: String, allowedDomains: [String], blockedDomains: [String]) -> RequestBody {
        let tool = RequestBody.Tool(
            type: toolType,
            name: "web_search",
            max_uses: maxSearches,
            allowed_domains: allowedDomains.isEmpty ? nil : allowedDomains,
            blocked_domains: allowedDomains.isEmpty && !blockedDomains.isEmpty ? blockedDomains : nil
        )
        return RequestBody(
            model: model,
            max_tokens: maxTokens,
            messages: [RequestBody.Message(role: "user", content: instruction(for: query))],
            tools: [tool]
        )
    }

    /// The search's sources in the order Anthropic returned them, at most
    /// `maxResults`. A search that failed throws (`searchError`). A reply
    /// that does not decode throws `decode`.
    static func results(from data: Data, maxResults: Int) throws -> [WebSearchService.Result] {
        let reply: Reply
        do {
            reply = try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            throw WebSearchService.SearchError.decode(String(describing: error))
        }
        let sources = reply.content.flatMap { $0.content?.sources ?? [] }
        if sources.isEmpty, let code = reply.content.compactMap({ $0.content?.errorCode }).first {
            throw searchError(code)
        }
        let kept = Array(sources.prefix(max(maxResults, 0)))
        let excerpts = excerptsByURL(reply.content)
        return kept.enumerated().map { index, source in
            result(source, rank: index, of: kept.count, excerpt: excerpts[source.url] ?? [])
        }
    }

    /// The error a failed search's code becomes, logged; the code names the
    /// failure and holds nothing of the user's.
    static func searchError(_ code: Reply.FailureCode) -> WebSearchService.SearchError {
        debugLog("[WebSearch] Anthropic search error: \(code.rawValue)", level: .warning)
        switch code {
        case .tooManyRequests: return .rateLimited
        case .invalidInput, .maxUsesExceeded, .queryTooLong, .unavailable, .unknown:
            return .network("Anthropic web search error: \(code.rawValue)")
        }
    }

    /// The reason in an error body Anthropic sent with a refused request
    /// (`{"error": {"type", "message"}}`), cut to `refusalMessageLimit`
    /// characters; nil when the body holds none. It describes the request
    /// or the account, and holds nothing of the user's: the request carried
    /// only the screened query.
    static func refusalMessage(from body: Data) -> String? {
        let decoded: ErrorBody
        do {
            decoded = try JSONDecoder().decode(ErrorBody.self, from: body)
        } catch {
            debugLog("[WebSearch] Anthropic's refusal had no readable error body", level: .warning)
            return nil
        }
        guard let message = decoded.error.message, !message.isEmpty else { return nil }
        return String(message.prefix(refusalMessageLimit))
    }

    static let refusalMessageLimit = 200

    /// For each cited address, the text the reply quotes from it, each
    /// once, in reply order.
    static func excerptsByURL(_ blocks: [Reply.Block]) -> [String: [String]] {
        blocks.filter { $0.type == "text" }.flatMap(citedLines).reduce(into: [:]) { excerpts, citation in
            excerpts[citation.url] = appending(citation.lines, to: excerpts[citation.url] ?? [])
        }
    }

    /// Each citation in `block` with an address: the address and the text
    /// quoted from it.
    static func citedLines(_ block: Reply.Block) -> [(url: String, lines: [String?])] {
        (block.citations ?? []).compactMap { citation in
            citation.url.map { (url: $0, lines: [citation.cited_text]) }
        }
    }

    /// `known`, then each of `lines`, trimmed, that is not empty and not
    /// already there.
    static func appending(_ lines: [String?], to known: [String]) -> [String] {
        lines.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .reduce(into: known) { kept, line in
                if !line.isEmpty, !kept.contains(line) { kept.append(line) }
            }
    }

    /// One source as `WebSearchService.Result`. Anthropic gives no relevance
    /// score, so `score` is the source's place in its order, first 1.
    static func result(_ source: Reply.Source, rank: Int, of count: Int, excerpt: [String]) -> WebSearchService.Result {
        WebSearchService.Result(
            title: source.title ?? source.url,
            url: source.url,
            content: excerpt.joined(separator: "\n"),
            score: count > 0 ? Double(count - rank) / Double(count) : 0,
            publishedDate: source.page_age
        )
    }
}

// MARK: - Wire format

extension ClaudeWebSearchRelay {
    /// The Messages request. Field names mirror the wire format; a nil
    /// domain list is left out.
    struct RequestBody: Encodable, Equatable {
        struct Message: Encodable, Equatable {
            let role: String
            let content: String
        }

        struct Tool: Encodable, Equatable {
            let type: String
            let name: String
            let max_uses: Int
            let allowed_domains: [String]?
            let blocked_domains: [String]?
        }

        let model: String
        let max_tokens: Int
        let messages: [Message]
        let tools: [Tool]
    }

    /// Anthropic's error body.
    struct ErrorBody: Decodable {
        struct Detail: Decodable {
            let message: String?
        }

        let error: Detail
    }

    /// The parts of the Messages reply the relay reads.
    struct Reply: Decodable {
        let content: [Block]

        struct Block: Decodable {
            let type: String
            let text: String?
            let citations: [Citation]?
            let content: SearchContent?
        }

        struct Citation: Decodable {
            let url: String?
            let cited_text: String?
        }

        struct Source: Decodable {
            let url: String
            let title: String?
            let page_age: String?
        }

        /// The object Anthropic sends in place of the result list when a
        /// search failed.
        struct SearchFailure: Decodable {
            let error_code: FailureCode
        }

        /// The error codes Anthropic documents for a failed search; a code
        /// it adds later is `unknown`, carrying it.
        enum FailureCode: Decodable, Equatable {
            case tooManyRequests, invalidInput, maxUsesExceeded, queryTooLong, unavailable
            case unknown(String)
        }

        /// A search's result list, or the error object Anthropic sends in its
        /// place when the search failed.
        enum SearchContent: Decodable {
            case sources([Source])
            case error(code: FailureCode)

            var sources: [Source] {
                if case let .sources(sources) = self { return sources }
                return []
            }

            var errorCode: FailureCode? {
                if case let .error(code) = self { return code }
                return nil
            }
        }
    }
}

// The decoders below live in extensions so the declaration nesting stays two
// deep, as in `AnthropicProvider`'s wire format.

extension ClaudeWebSearchRelay.Reply.Block {
    private enum CodingKeys: String, CodingKey { case type, text, citations, content }

    /// Only a search result's `content` is read: other blocks' content has
    /// another shape.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        citations = try container.decodeIfPresent([ClaudeWebSearchRelay.Reply.Citation].self, forKey: .citations)
        content = try type == "web_search_tool_result"
            ? container.decodeIfPresent(ClaudeWebSearchRelay.Reply.SearchContent.self, forKey: .content) : nil
    }
}

extension ClaudeWebSearchRelay.Reply.SearchContent {
    /// A list is the results; anything else must be the error object, or the
    /// reply does not decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        do {
            self = .sources(try container.decode([ClaudeWebSearchRelay.Reply.Source].self))
        } catch DecodingError.typeMismatch {
            self = .error(code: try container.decode(ClaudeWebSearchRelay.Reply.SearchFailure.self).error_code)
        }
    }
}

extension ClaudeWebSearchRelay.Reply.FailureCode {
    init(from decoder: Decoder) throws {
        self = Self(code: try decoder.singleValueContainer().decode(String.self))
    }

    init(code: String) {
        switch code {
        case "too_many_requests": self = .tooManyRequests
        case "invalid_input": self = .invalidInput
        case "max_uses_exceeded": self = .maxUsesExceeded
        case "query_too_long": self = .queryTooLong
        case "unavailable": self = .unavailable
        default: self = .unknown(code)
        }
    }

    /// The code as Anthropic writes it.
    var rawValue: String {
        switch self {
        case .tooManyRequests: "too_many_requests"
        case .invalidInput: "invalid_input"
        case .maxUsesExceeded: "max_uses_exceeded"
        case .queryTooLong: "query_too_long"
        case .unavailable: "unavailable"
        case let .unknown(code): code
        }
    }
}
