@testable import Emuqu
import XCTest

/// The search routes' request building, status mapping and reply parsing,
/// Tavily's and the Claude relay's, driven through an injected transport so
/// no test reaches the network.
final class WebSearchServiceTests: XCTestCase {
    /// Two results: a complete one, and one without a URL that must be dropped.
    private let reply = Data("""
    {
      "results": [
        {
          "title": "HRV and training load", "url": "https://pubmed.ncbi.nlm.nih.gov/1",
          "content": "Excerpt", "score": 0.9, "published_date": "2024-05-01"
        },
        { "title": "No URL", "content": "Dropped" }
      ]
    }
    """.utf8)

    func testSearchPostsToTavilyWithTheKeyAndParsesCompleteResults() async throws {
        let stub = StubHTTPTransport(body: reply)
        let service = WebSearchService(settingsManager: .shared, apiKeyStore: .shared, claudeMayReceive: { false }, transport: stub.transport)
        let query = try WebSearchQueryScreen.screened("hrv")
        let results = try await service.send(query: query, intent: .research, maxResults: 3, apiKey: "test-key")
        let sent = await stub.requests
        let request = try XCTUnwrap(sent.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(request.url?.absoluteString, "https://api.tavily.com/search")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        XCTAssertEqual(body["query"] as? String, "hrv")
        XCTAssertEqual(body["max_results"] as? Int, 3)
        XCTAssertEqual(body["include_domains"] as? [String], WebSearchService.researchAuthorityDomains)
        XCTAssertEqual(results, [WebSearchService.Result(
            title: "HRV and training load", url: "https://pubmed.ncbi.nlm.nih.gov/1",
            content: "Excerpt", score: 0.9, publishedDate: "2024-05-01"
        )])
    }

    func testHTTP429IsReportedAsRateLimited() async throws {
        let stub = StubHTTPTransport(status: 429, body: Data())
        let service = WebSearchService(settingsManager: .shared, apiKeyStore: .shared, claudeMayReceive: { false }, transport: stub.transport)
        let query = try WebSearchQueryScreen.screened("hrv")
        do {
            _ = try await service.send(query: query, intent: .general, maxResults: 5, apiKey: "test-key")
            XCTFail("A 429 must throw")
        } catch {
            guard case WebSearchService.SearchError.rateLimited = error else {
                return XCTFail("Expected rateLimited, got \(error)")
            }
        }
    }

    // MARK: - Route

    /// Tavily whenever its key is saved; Claude only with no Tavily key, a
    /// Claude key and Claude allowed a request; otherwise none. An empty key
    /// counts as none.
    func testTavilyIsFirstAndClaudeSearchesOnlyWithoutATavilyKey() {
        XCTAssertEqual(WebSearchService.route(tavilyKey: "t", claudeKey: "c", claudeMayReceive: true), .tavily(apiKey: "t"))
        XCTAssertEqual(WebSearchService.route(tavilyKey: "t", claudeKey: nil, claudeMayReceive: false), .tavily(apiKey: "t"))
        XCTAssertEqual(WebSearchService.route(tavilyKey: nil, claudeKey: "c", claudeMayReceive: true), .claude(apiKey: "c"))
        XCTAssertEqual(WebSearchService.route(tavilyKey: "", claudeKey: "c", claudeMayReceive: true), .claude(apiKey: "c"))
        XCTAssertNil(WebSearchService.route(tavilyKey: nil, claudeKey: "c", claudeMayReceive: false))
        XCTAssertNil(WebSearchService.route(tavilyKey: nil, claudeKey: nil, claudeMayReceive: true))
        XCTAssertNil(WebSearchService.route(tavilyKey: nil, claudeKey: "", claudeMayReceive: true))
    }

    /// Web search is on only with the setting on and a route to search
    /// through.
    func testWebSearchIsOnOnlyWithTheSettingAndASearchRoute() {
        XCTAssertTrue(WebSearchService.isOn(setting: true, hasSearchRoute: true))
        XCTAssertFalse(WebSearchService.isOn(setting: true, hasSearchRoute: false))
        XCTAssertFalse(WebSearchService.isOn(setting: false, hasSearchRoute: true))
        XCTAssertFalse(WebSearchService.isOn(setting: false, hasSearchRoute: false))
    }

    // MARK: - Claude relay

    /// A reply shaped as Anthropic documents it: the model's preamble, the
    /// search call, two results (page text encrypted), and two cited
    /// sentences, both citing the first result.
    private let claudeReply = Data("""
    {
      "role": "assistant",
      "stop_reason": "end_turn",
      "content": [
        { "type": "text", "text": "I'll search for that." },
        { "type": "server_tool_use", "id": "srvtoolu_1", "name": "web_search", "input": { "query": "hrv" } },
        { "type": "web_search_tool_result", "tool_use_id": "srvtoolu_1", "content": [
          { "type": "web_search_result", "url": "https://pubmed.ncbi.nlm.nih.gov/1", "title": "HRV and training load",
            "encrypted_content": "Eq…", "page_age": "May 1, 2024" },
          { "type": "web_search_result", "url": "https://kubios.com/hrv", "title": "HRV basics", "encrypted_content": "Eq…" }
        ] },
        { "type": "text", "text": "HRV falls after hard training.", "citations": [
          { "type": "web_search_result_location", "url": "https://pubmed.ncbi.nlm.nih.gov/1", "title": "HRV and training load",
            "encrypted_index": "Eo…", "cited_text": "HRV decreased after high-intensity sessions." }
        ] },
        { "type": "text", "text": "It recovers within days.", "citations": [
          { "type": "web_search_result_location", "url": "https://pubmed.ncbi.nlm.nih.gov/1", "title": "HRV and training load",
            "encrypted_index": "Eo…", "cited_text": "HRV decreased after high-intensity sessions." }
        ] }
      ]
    }
    """.utf8)

    /// The decoded body the relay sent, and the request.
    private func sentClaudeRequest(_ stub: StubHTTPTransport) async throws -> (URLRequest, [String: Any]) {
        let sent = await stub.requests
        XCTAssertEqual(sent.count, 1)
        let request = try XCTUnwrap(sent.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        return (request, body)
    }

    /// The request to Anthropic holds the screened query and nothing else of
    /// the user's: no system prompt, one user message that is the fixed
    /// instruction around the query, the cheapest listed model, and the
    /// search tool limited to one search over the intent's authority list.
    func testTheClaudeRelaySendsOnlyTheScreenedQuery() async throws {
        let stub = StubHTTPTransport(body: claudeReply)
        let service = WebSearchService(settingsManager: .shared, apiKeyStore: .shared, claudeMayReceive: { true }, transport: stub.transport)
        let query = try WebSearchQueryScreen.screened("hrv after hard training")
        _ = try await service.sendThroughClaude(query: query, intent: .research, maxResults: 5, apiKey: "test-claude-key")
        let (request, body) = try await sentClaudeRequest(stub)
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test-claude-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertEqual(Set(body.keys), ["model", "max_tokens", "messages", "tools"])
        XCTAssertEqual(body["model"] as? String, "claude-haiku-4-5-20251001")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?["role"] as? String, "user")
        XCTAssertEqual(messages.first?["content"] as? String, ClaudeWebSearchRelay.instruction(for: query))
        let placeholder = try ClaudeWebSearchRelay.request(
            query: try WebSearchQueryScreen.screened("PLACEHOLDER"),
            allowedDomains: WebSearchService.researchAuthorityDomains, blockedDomains: WebSearchService.excludeDomains, apiKey: "test-claude-key"
        )
        let sentText = try XCTUnwrap(request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        let placeholderText = try XCTUnwrap(placeholder.httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
        XCTAssertEqual(sentText, placeholderText.replacingOccurrences(of: "PLACEHOLDER", with: query.text), "the body holds more than the query")
        let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools.first?["type"] as? String, "web_search_20250305")
        XCTAssertEqual(tools.first?["name"] as? String, "web_search")
        XCTAssertEqual(tools.first?["max_uses"] as? Int, 1)
        XCTAssertEqual(tools.first?["allowed_domains"] as? [String], WebSearchService.researchAuthorityDomains)
        XCTAssertNil(tools.first?["blocked_domains"], "Anthropic refuses a request with both domain lists")
    }

    /// A general search has no authority list, so it sends the blocked list
    /// alone.
    func testAGeneralClaudeSearchSendsTheBlockedListAlone() async throws {
        let stub = StubHTTPTransport(body: claudeReply)
        let service = WebSearchService(settingsManager: .shared, apiKeyStore: .shared, claudeMayReceive: { true }, transport: stub.transport)
        _ = try await service.sendThroughClaude(query: try WebSearchQueryScreen.screened("hrv"), intent: .general, maxResults: 5, apiKey: "k")
        let (_, body) = try await sentClaudeRequest(stub)
        let tool = try XCTUnwrap((body["tools"] as? [[String: Any]])?.first)
        XCTAssertNil(tool["allowed_domains"])
        XCTAssertEqual(tool["blocked_domains"] as? [String], WebSearchService.excludeDomains)
    }

    /// Each result keeps Anthropic's order, title, address and page age; its
    /// content is the text the reply quotes from it, each quote once, and
    /// none of the reply's own sentences. A result nothing cites has no
    /// content. `maxResults` cuts
    /// the list.
    func testTheClaudeRelayReadsSourcesAndCitations() throws {
        let results = try ClaudeWebSearchRelay.results(from: claudeReply, maxResults: 5)
        XCTAssertEqual(results, [
            WebSearchService.Result(
                title: "HRV and training load", url: "https://pubmed.ncbi.nlm.nih.gov/1",
                content: "HRV decreased after high-intensity sessions.",
                score: 1, publishedDate: "May 1, 2024"
            ),
            WebSearchService.Result(title: "HRV basics", url: "https://kubios.com/hrv", content: "", score: 0.5, publishedDate: nil)
        ])
        XCTAssertEqual(try ClaudeWebSearchRelay.results(from: claudeReply, maxResults: 1).map(\.url), ["https://pubmed.ncbi.nlm.nih.gov/1"])
    }

    /// A search Anthropic could not run comes back with HTTP 200 and an
    /// error object: `too_many_requests` is a rate limit, any other code,
    /// one Anthropic adds later included, a network error. HTTP 429 is a
    /// rate limit too; 400, 401 and 403 are Anthropic refusing the Claude
    /// key's request; another failing status is a network error, and a reply
    /// that is not the Messages shape a decode error.
    func testTheClaudeRelayMapsFailures() async throws {
        let searchFailed = { (code: String) in
            Data(#"{"content":[{"type":"web_search_tool_result","tool_use_id":"s","content":{"type":"web_search_tool_result_error","error_code":"\#(code)"}}]}"#.utf8)
        }
        XCTAssertEqual(try relayError(body: searchFailed("too_many_requests")), "rateLimited")
        XCTAssertEqual(try relayError(body: searchFailed("max_uses_exceeded")), "network")
        XCTAssertEqual(try relayError(body: searchFailed("a_code_added_later")), "network")
        XCTAssertEqual(try relayError(body: Data(#"{"results":[]}"#.utf8)), "decode")
        let limited = try await relayError(status: 429)
        XCTAssertEqual(limited, "rateLimited")
        for status in [400, 401, 403] {
            let refused = try await relayError(status: status)
            XCTAssertEqual(refused, "claudeRefused", "HTTP \(status)")
        }
        let failed = try await relayError(status: 500)
        XCTAssertEqual(failed, "network")
    }

    /// The case name of the error parsing `body` throws.
    private func relayError(body: Data) throws -> String {
        do {
            _ = try ClaudeWebSearchRelay.results(from: body, maxResults: 5)
            return "none"
        } catch let error as WebSearchService.SearchError {
            return caseName(error)
        }
    }

    /// The case name of the error a relay answered with HTTP `status` throws.
    private func relayError(status: Int) async throws -> String {
        let stub = StubHTTPTransport(status: status, body: Data())
        let service = WebSearchService(settingsManager: .shared, apiKeyStore: .shared, claudeMayReceive: { true }, transport: stub.transport)
        do {
            _ = try await service.sendThroughClaude(query: try WebSearchQueryScreen.screened("hrv"), intent: .general, maxResults: 5, apiKey: "k")
            return "none"
        } catch let error as WebSearchService.SearchError {
            return caseName(error)
        }
    }

    /// A refusal tells the model Anthropic's reason and that a Tavily key
    /// lets Flo search; the reason is read from Anthropic's error body.
    @MainActor func testAClaudeRefusalTellsTheModelAnthropicsReasonAndTheTavilyWay() throws {
        let body = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low."}}"#.utf8)
        let message = try XCTUnwrap(ClaudeWebSearchRelay.refusalMessage(from: body))
        XCTAssertEqual(message, "Your credit balance is too low.")
        XCTAssertNil(ClaudeWebSearchRelay.refusalMessage(from: Data("not json".utf8)))
        let note = WebSearchNamespace.failureNote(.claudeRefused(status: 400, message: message))
        XCTAssertEqual(note.reason, .notRecorded)
        XCTAssertTrue(note.detail.contains("Your credit balance is too low."), note.detail)
        XCTAssertTrue(note.detail.contains("Tavily"), note.detail)
        XCTAssertTrue(WebSearchNamespace.failureNote(.claudeRefused(status: 401, message: nil)).detail.contains("no reason"))
    }

    private func caseName(_ error: WebSearchService.SearchError) -> String {
        switch error {
        case .notEnabled: "notEnabled"
        case .noRoute: "noRoute"
        case .network: "network"
        case .decode: "decode"
        case .rateLimited: "rateLimited"
        case .claudeRefused: "claudeRefused"
        case .queryRefused: "queryRefused"
        }
    }
}
