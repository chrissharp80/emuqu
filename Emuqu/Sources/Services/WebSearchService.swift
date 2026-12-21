import Foundation

// MARK: - WebSearchService
//
// Runs the `web.search` action in the fact catalog through one of two
// routes, chosen fresh for every search (`Route`):
//
//   • Tavily (https://tavily.com), with the user's own Tavily key. First
//     whenever a key is saved, whichever assistant asked.
//   • Claude, with the user's own Claude key, when no Tavily key is saved,
//     a Claude key is, and Claude may receive a request now (Flo on, its
//     data-sharing notice accepted, not switched off). The screened query is
//     sent alone in a request of its own to Anthropic, whose server-side
//     web search runs it (`ClaudeWebSearchRelay`).
//
// Why Tavily over Brave / Perplexity / Exa / Serper for THIS app:
//   • Native `include_domains` / `exclude_domains` parameters — critical
//     for a health app. We constrain searches to authoritative sources
//     (PubMed, manufacturer docs, established training-science blogs)
//     and exclude known-bad ones (supplement spam, content farms).
//   • Snippets are pre-formatted Markdown excerpts the LLM can consume
//     directly — no HTML scrubbing in Swift.
//   • REST/JSON, single endpoint. No SDK to maintain.
//   • Free tier: 1000 searches/month covers a typical user; ~$0.008/search
//     after.
//
// Off by default. The user must switch on web search in Settings → Flo, and
// the switch turns on only while a route exists. The system-prompt overlay
// enforces "no medical-protocol synthesis from search results; always cite
// source URLs in the response."
//
// Every query passes `WebSearchQueryScreen` before it is sent, on either
// route: a query carrying a figure, an age band or a sex is refused, so no
// value of the user's reaches Tavily or Anthropic's search. Every cloud
// model searches through here. Anthropic's server-side tool is never
// declared on a chat turn, where it would run a query the model wrote before
// the app could screen it.
//
// **Concurrency note**: this type is intentionally NOT @MainActor. The
// fact resolver that calls `web.search` runs on the main actor and awaits
// the search inside a 15 s timeout race (`racedSearch`). Being nonisolated
// keeps the request and the response decoding off the main actor while the
// resolver is suspended. The class has no UI state, so main-actor isolation
// would buy nothing. Only the route is read on the main actor, where
// consent lives.
final class WebSearchService: Sendable {
    /// Sends the search request: `HTTPTransport.live` in the app, a stub in
    /// tests.
    private let transport: HTTPTransport
    /// The settings whose web-search switch gates every search.
    private let settingsManager: SettingsManager
    /// The keychain the Tavily and Claude keys are read from.
    private let apiKeyStore: APIKeyStore
    /// Whether a request may go to Anthropic now: Flo on, Claude's
    /// data-sharing notice accepted and Claude not switched off
    /// (`AIProviderServices.maySend(to:)` in the app).
    private let claudeMayReceive: @MainActor @Sendable () -> Bool

    init(
        settingsManager: SettingsManager,
        apiKeyStore: APIKeyStore,
        claudeMayReceive: @escaping @MainActor @Sendable () -> Bool,
        transport: HTTPTransport = .live
    ) {
        self.settingsManager = settingsManager
        self.apiKeyStore = apiKeyStore
        self.claudeMayReceive = claudeMayReceive
        self.transport = transport
    }

    /// Where a search goes, with the key it is sent with.
    enum Route: Equatable, Sendable {
        /// Tavily, with the user's Tavily key.
        case tavily(apiKey: String)
        /// Anthropic's server-side search, with the user's Claude key
        /// (`ClaudeWebSearchRelay`).
        case claude(apiKey: String)
    }

    /// Tavily whenever its key is saved; else Claude, when its key is saved
    /// and Claude may receive a request; else none. An empty key counts as
    /// none.
    static func route(tavilyKey: String?, claudeKey: String?, claudeMayReceive: Bool) -> Route? {
        if let tavilyKey, !tavilyKey.isEmpty { return .tavily(apiKey: tavilyKey) }
        guard claudeMayReceive, let claudeKey, !claudeKey.isEmpty else { return nil }
        return .claude(apiKey: claudeKey)
    }

    /// The route a search would take now.
    @MainActor
    var currentRoute: Route? {
        Self.route(
            tavilyKey: apiKeyStore.serviceKey(for: .tavilyWebSearch),
            claudeKey: apiKeyStore.key(for: .anthropic),
            claudeMayReceive: claudeMayReceive()
        )
    }

    /// Whether any search could run now, the setting aside.
    @MainActor
    var hasRoute: Bool { currentRoute != nil }

    /// Whether web search is on, as Settings → Flo shows it and Flo reads
    /// it: the user's setting, and a route to search through. With no route
    /// nothing searches whatever the setting says.
    static func isOn(setting: Bool, hasSearchRoute: Bool) -> Bool {
        setting && hasSearchRoute
    }

    /// Curated authority-domain whitelist for "research" intent searches.
    /// Anchored to peer-reviewed sources and established training-science
    /// authorities. Skips Reddit, Pinterest, Medium-flavoured wellness
    /// blogs, and supplement marketing pages by exclusion.
    static let researchAuthorityDomains: [String] = [
        // Peer-reviewed / academic
        "pubmed.ncbi.nlm.nih.gov",
        "ncbi.nlm.nih.gov",
        "scholar.google.com",
        "frontiersin.org",
        "journals.physiology.org",
        "europepmc.org",
        "nature.com",
        "sciencedirect.com",
        // Established training-science publishers
        "intervals.icu",
        "fellrnr.com",
        "trainingpeaks.com",
        "joefrielsblog.com",
        "alancouzens.com",
        "stephenseilerphd.com",
        "marcoaltini.com",
        // Sleep / HRV research labs + companies
        "kubios.com",
        "elitehrv.com",
        "hrv4training.com",
        "ouraring.com",
        // Standards bodies + clinicians
        "acsm.org",        // American College of Sports Medicine
        "uptodate.com",
        "mayoclinic.org",
        "clevelandclinic.org"
    ]

    /// Manufacturer-docs whitelist for hardware/firmware questions ("what's
    /// the H10 battery spec?", "is there a Stryd firmware update?").
    static let manufacturerAuthorityDomains: [String] = [
        "polar.com",
        "support.polar.com",
        "garmin.com",
        "support.garmin.com",
        "stryd.com",
        "concept2.com",
        "wahoofitness.com",
        "support.wahoofitness.com",
        "tacx.com",
        "saris.com",
        "apple.com",
        "support.apple.com",
        "developer.apple.com",
        "zwift.com",
        "support.zwift.com"
    ]

    /// Always-excluded domains. Supplement spam, low-effort content farms,
    /// platforms where health misinformation propagates without filter.
    /// Apply to ALL searches regardless of intent. Anthropic's search takes
    /// an allowed list or a blocked list, not both, so on the Claude route
    /// only a general search sends this list; an authority list holds none
    /// of these domains.
    static let excludeDomains: [String] = [
        "pinterest.com",
        "quora.com",
        "answers.yahoo.com",
        "wikihow.com",
        "ehow.com"
    ]

    enum Intent: String, Codable, Sendable {
        /// Research questions ("what does the literature say about α1 and
        /// LT1?"). Constrained to `researchAuthorityDomains`.
        case research
        /// Hardware/firmware/manufacturer questions. Constrained to
        /// `manufacturerAuthorityDomains`.
        case manufacturer
        /// Open web — no whitelist, only the global exclude list. Use
        /// when neither research nor manufacturer fits (rare).
        case general
    }

    struct Result: Codable, Equatable, Sendable {
        let title: String
        let url: String
        let content: String
        let score: Double
        let publishedDate: String?
    }

    enum SearchError: Error, LocalizedError, Sendable {
        case notEnabled
        /// No Tavily key, and no Claude key that may be used to search.
        case noRoute
        case network(String)
        case decode(String)
        case rateLimited
        /// Anthropic refused the request made with the user's Claude key
        /// (HTTP 400, 401 or 403), with the reason its error body gives
        /// (`ClaudeWebSearchRelay.refusalMessage`): a bad key, an account
        /// out of credit, an organization that does not allow web search, or
        /// a request it would not take.
        case claudeRefused(status: Int, message: String?)
        /// The query would carry a value of the user's to the search
        /// service (`WebSearchQueryScreen`); nothing was sent.
        case queryRefused(WebSearchQueryScreen.Refusal)

        var errorDescription: String? {
            switch self {
            case .notEnabled: return "Web search is disabled in Settings"
            case .noRoute: return "No Tavily API key, and no Claude key that may search"
            case .network(let s): return "Network error: \(s)"
            case .decode(let s): return "Decode error: \(s)"
            case .rateLimited: return "Web search rate limit hit"
            case let .claudeRefused(status, message): return "Anthropic refused the search with the Claude key (HTTP \(status)): \(message ?? "no reason given")"
            case .queryRefused(let refusal): return "Search query refused: it holds \(refusal.logLabel)"
            }
        }
    }

    /// Searches for `query`, screened before anything is sent
    /// (`WebSearchQueryScreen`), through the route read now. A missing
    /// route is reported before the switch: without one nothing can search,
    /// and Settings turns the switch on only while one exists.
    func search(
        query: String,
        intent: Intent = .research,
        maxResults: Int = 5
    ) async throws -> [Result] {
        guard let route = await currentRoute else {
            throw SearchError.noRoute
        }
        guard settingsManager.settingsSnapshot.enableWebSearch else {
            throw SearchError.notEnabled
        }
        let screened: ScreenedWebQuery
        do throws(WebSearchQueryScreen.Refusal) {
            screened = try WebSearchQueryScreen.screened(query)
        } catch {
            throw SearchError.queryRefused(error)
        }
        switch route {
        case let .tavily(apiKey):
            return try await send(query: screened, intent: intent, maxResults: maxResults, apiKey: apiKey)
        case let .claude(apiKey):
            return try await sendThroughClaude(query: screened, intent: intent, maxResults: maxResults, apiKey: apiKey)
        }
    }

    /// One Tavily search with `apiKey`, past the settings, key and query
    /// checks: builds the request, sends it through `transport`, maps the
    /// HTTP status and parses the results. A transport error is thrown
    /// unchanged. It takes only a screened query, so nothing reaches Tavily
    /// without `WebSearchQueryScreen`.
    func send(query: ScreenedWebQuery, intent: Intent, maxResults: Int, apiKey: String) async throws -> [Result] {
        let request = try Self.tavilyRequest(
            query: query, intent: intent, maxResults: maxResults, apiKey: apiKey
        )
        let (data, response) = try await transport.send(request)
        try Self.checkStatus(response)
        return try Self.parse(data: data)
    }

    /// One search run by Anthropic with the user's Claude key, past the
    /// settings, route and query checks: the screened query alone, in a
    /// request of its own (`ClaudeWebSearchRelay.request`). A transport
    /// error is thrown unchanged.
    func sendThroughClaude(query: ScreenedWebQuery, intent: Intent, maxResults: Int, apiKey: String) async throws -> [Result] {
        let request = try ClaudeWebSearchRelay.request(
            query: query, allowedDomains: Self.authorityDomains(for: intent), blockedDomains: Self.excludeDomains, apiKey: apiKey
        )
        let (data, response) = try await transport.send(request)
        try Self.checkClaudeStatus(response, body: data)
        return try ClaudeWebSearchRelay.results(from: data, maxResults: min(max(maxResults, 1), 10))
    }

    private static func tavilyRequest(
        query: ScreenedWebQuery, intent: Intent, maxResults: Int, apiKey: String
    ) throws -> URLRequest {
        var body: [String: Any] = [
            "query": query.text,
            "search_depth": "basic",
            "max_results": min(max(maxResults, 1), 10),
            "exclude_domains": Self.excludeDomains,
            "include_answer": false,
            "include_raw_content": false
        ]
        let includeDomains = authorityDomains(for: intent)
        if !includeDomains.isEmpty { body["include_domains"] = includeDomains }
        guard let url = URL(string: "https://api.tavily.com/search") else {
            throw SearchError.network("malformed endpoint")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Research and manufacturer intents restrict the search to their own
    /// authority lists; a general query searches the open web.
    static func authorityDomains(for intent: Intent) -> [String] {
        switch intent {
        case .research: researchAuthorityDomains
        case .manufacturer: manufacturerAuthorityDomains
        case .general: []
        }
    }

    /// 429 is `rateLimited`, any other status outside 2xx a `network`
    /// error carrying it, on either route.
    static func checkStatus(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw SearchError.network("non-HTTP response")
        }
        if http.statusCode == 429 {
            throw SearchError.rateLimited
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            debugLog("[WebSearchService] search HTTP failure: \(http.statusCode)", level: .warning)
            throw SearchError.network("HTTP \(http.statusCode)")
        }
    }

    /// `checkStatus`, with Anthropic's refusals of the request itself (400
    /// invalid request or credit, 401 key, 403 permission) as
    /// `claudeRefused`, carrying the reason Anthropic gives, so the user is
    /// told what Anthropic said and that searching works with a Tavily key.
    static func checkClaudeStatus(_ response: URLResponse, body: Data) throws {
        if let status = (response as? HTTPURLResponse)?.statusCode, [400, 401, 403].contains(status) {
            let message = ClaudeWebSearchRelay.refusalMessage(from: body)
            debugLog("[WebSearchService] Anthropic refused the search: HTTP \(status) \(message ?? "")", level: .warning)
            throw SearchError.claudeRefused(status: status, message: message)
        }
        try checkStatus(response)
    }

    /// The Tavily response shape. Field names mirror the wire format.
    private struct TavilyResponse: Decodable {
        struct Item: Decodable {
            let title: String?
            let url: String?
            let content: String?
            let score: Double?
            let published_date: String?
        }

        let results: [Item]
    }

    private static func parse(data: Data) throws -> [Result] {
        let decoded: TavilyResponse
        do {
            decoded = try JSONDecoder().decode(TavilyResponse.self, from: data)
        } catch {
            throw SearchError.decode(String(describing: error))
        }
        return decoded.results.compactMap { item in
            guard let title = item.title, let url = item.url, let content = item.content else {
                return nil
            }
            return Result(
                title: title,
                url: url,
                content: content,
                score: item.score ?? 0,
                publishedDate: item.published_date
            )
        }
    }
}
