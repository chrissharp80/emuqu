import CoreLocation
import CoreMotion
import Foundation
import os

// The app.settings toggles and the web.search action (Tavily, or Anthropic with the Claude key).

// MARK: - app.settings.* namespace (toggles)
//
// User-facing setting toggles. Useful when the AI suggests an action
// that depends on a feature being enabled (e.g. "I'd recommend turning
// on HRV-enhanced Watch sleep stages, but only if your strap is
// regularly worn overnight" — the AI can verify the toggle state first).
struct AppSettingsNamespace: FactNamespaceResolver {
    let namespace = "app"
    let settings: @Sendable () -> UserSettings

    var entries: [FactEntry] {
        [
            appSettingsSleepIntegrationOnEntry,
            appSettingsSleepHrvAugmentationOnEntry,
            appSettingsPenalizeMissingSleepOnEntry,
            trainingLoadIntegrationOnEntry,
            appSettingsZwiftBroadcastOnEntry,
            appSettingsHealthkitExportOnEntry
        ]
    }

    private var appSettingsSleepIntegrationOnEntry: FactEntry {
        .fixed(
            key: "app.settings.sleep_integration_on",
            description: "Whether HealthKit sleep data is folded into recovery scoring. When off, the score is HRV-only.",
            valueType: "Bool"
        ) { .boolean(self.settings().enableSleepIntegration) }
    }

    private var appSettingsSleepHrvAugmentationOnEntry: FactEntry {
        .fixed(
            key: "app.settings.sleep_hrv_augmentation_on",
            description: "Whether Apple Watch sleep stages get HRV-based refinement using chest-strap RR data. Off by default.",
            valueType: "Bool"
        ) { .boolean(self.settings().enableHRVSleepAugmentation) }
    }

    private var appSettingsPenalizeMissingSleepOnEntry: FactEntry {
        .fixed(
            key: "app.settings.penalize_missing_sleep_on",
            description: "Whether the recovery score is penalised when sleep integration is on but no sleep was found for the night. Off by default.",
            valueType: "Bool"
        ) { .boolean(self.settings().penalizeMissingSleep) }
    }

    private var trainingLoadIntegrationOnEntry: FactEntry {
        .fixed(
            key: "app.settings.training_load_integration_on",
            description: "Whether training load is tracked: ATL / CTL / TSB from the user's workouts, shown beside the recovery score on the Load & Trajectory page. Training load is never counted in the recovery score itself.",
            valueType: "Bool"
        ) { .boolean(self.settings().enableTrainingLoadIntegration) }
    }

    /// What Settings → Wearables shows on this device: the setting, and this
    /// device's acceptance of the broadcast disclosure. A setting restored from
    /// iCloud without that acceptance does not broadcast, so it reads as off.
    private var appSettingsZwiftBroadcastOnEntry: FactEntry {
        .fixed(
            key: "app.settings.zwift_broadcast_on",
            description: "Whether the Zwift / TrainerRoad / Rouvy BLE peripheral broadcast is enabled in Settings on this device. The actual advertising state is at app.devices.zwift_broadcast.advertising.",
            valueType: "Bool"
        ) { .boolean(BroadcasterDisclosure.allowsBroadcast(settingEnabled: self.settings().enableZwiftBroadcast)) }
    }

    private var appSettingsHealthkitExportOnEntry: FactEntry {
        .fixed(
            key: "app.settings.healthkit_export_on",
            description: "Whether Emuqu automatically writes HRV, heart rate, sleep and the workouts it records to Apple Health.",
            valueType: "Bool"
        ) { .boolean(self.settings().enableHealthKitExport) }
    }
}

// There is no lock-protected box bridging `Task.detached` results back
// across a `DispatchSemaphore` wait: awaitable resolvers are
// `.fixedAsync` / `.actionAsync` and suspend on
// `FactResolveTimeout.withTimeout(_:onDeadline:_:)` (FactCatalog.swift).

// MARK: - web.* namespace (web search)
//
// The AI's only window onto the open web. Two surfaces:
//   • `web.available` — cheap read; tells the AI whether web.search is
//     callable RIGHT NOW (toggle on + a search route). Saves a wasted action
//     call when the user hasn't enabled it.
//   • `web.search` — the action. Multi-param (query + intent), routes
//     through `services.webSearchService` which gates on the Settings
//     toggle, the route (a Tavily key, or a Claude key Claude may be sent a
//     request with), the query screen and the curated domain whitelists.
//
// Why an action and not a read entry: it has side effects (third-party
// API call, billed against the user's Tavily or Anthropic account) and takes
// multi-string args that the read-entry single-string-param shape
// doesn't accommodate. The system-prompt overlay's mutation-tool rules
// apply here AND `web.search` gets its own additional safety rule
// (no medical-protocol synthesis, always cite source URLs).
struct WebSearchNamespace: FactNamespaceResolver {
    let namespace = "web"
    let services: FactServices

    var entries: [FactEntry] {
        [
            webAvailableEntry,
            webSearchEntry
        ]
    }

    private var webAvailableEntry: FactEntry {
        .fixed(
            key: "web.available",
            description: Self.webAvailableDescription,
            valueType: "Bool"
        ) {
            .boolean(WebSearchService.isOn(setting: services.settings.enableWebSearch, hasSearchRoute: services.webSearchService.hasRoute))
        }
    }

    private static let webAvailableDescription = """
    Whether the AI can currently search the web. True iff the user switched on 'Allow web search' in Settings → Flo → Web Search AND a search can be sent: their own Tavily API key is saved, or, without one, \
    Claude is set up with their Claude key and its data-sharing notice accepted. Every model searches by calling `web.search`; the query goes to Tavily, or to Anthropic, which runs the search, when no \
    Tavily key is saved. When false, refuse 'look it up' / 'search for' requests and tell the user web search needs a Tavily API key, or Claude set up with their Claude key: add either in Settings → Flo, \
    where 'Allow web search' can then be switched on under Web Search.
    """

    private var webSearchEntry: FactEntry {
        .actionAsync(
            key: "web.search",
            description: Self.webSearchDescription,
            parameters: [
                ActionParam("query", "The search query. Plain English, 3–12 words. Example: 'DFA alpha1 lactate threshold validation'."),
                ActionParam("intent", "One of 'research', 'manufacturer', 'general'. Default 'research'.", required: false),
                ActionParam("max_results", "How many results to return (1–10). Default 5. Use fewer for narrow questions, more for surveys.", required: false)
            ],
            writes: .readOnly
        ) { args in await self.resolveWebSearch(args) }
    }

    @MainActor private func resolveWebSearch(_ args: [String: String]) async -> FactValue {
        guard let q = args["query"]?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "query is required and must be non-empty")
        }
        let intent = searchIntent(args["intent"])
        let maxResults: Int
        do throws(FactArgumentError) {
            maxResults = try FactNumericArgument.maxResults.integer(args["max_results"] ?? "5")
        } catch {
            return error.factValue
        }
        let webStartedAt = Date()
        debugLog("[WebSearch] action fired: query of \(q.count) characters, intent=\(intent.rawValue) max=\(maxResults)")
        let raced = await racedSearch(query: q, intent: intent, maxResults: maxResults)
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(webStartedAt))
        guard let capturedResult = raced else {
            debugLog("[WebSearch] TIMEOUT after \(elapsed)s — the search didn't answer within the 15 s budget", level: .warning)
            return .missing(reason: .internalError, detail: "web search request timed out (>15s)")
        }
        return searchOutcome(capturedResult, query: q, intent: intent, elapsed: elapsed)
    }

    @MainActor private func searchOutcome(
        _ capturedResult: Result<[WebSearchService.Result], WebSearchService.SearchError>,
        query q: String,
        intent: WebSearchService.Intent,
        elapsed: String
    ) -> FactValue {
        switch capturedResult {
        case let .success(results):
            return searchResults(results, query: q, intent: intent, elapsed: elapsed)
        case let .failure(error):
            return searchFailure(error, elapsed: elapsed)
        }
    }

    private func searchIntent(_ raw: String?) -> WebSearchService.Intent {
        switch raw?.lowercased() {
        case "manufacturer": return .manufacturer
        case "general": return .general
        default: return .research
        }
    }

    // A suspending timeout race (`AssistantTimeout.webSearch`), so the main
    // actor is never parked. WebSearchService is non-@MainActor, so the
    // transport await runs off-main while this resolver suspends. The race
    // only stops a wedged request hanging the assistant.
    //
    // Every call logs a [WebSearch] line with its outcome, because the
    // failure modes (model never calls it, no search route, the search
    // service erroring) look identical to the user and only the log tells
    // them apart.
    @MainActor private func racedSearch(
        query q: String,
        intent: WebSearchService.Intent,
        maxResults: Int
    ) async -> Result<[WebSearchService.Result], WebSearchService.SearchError>? {
        await FactResolveTimeout.withTimeout(.webSearch) {
            do {
                let results = try await services.webSearchService.search(
                    query: q, intent: intent, maxResults: maxResults
                )
                return .success(results)
            } catch let error as WebSearchService.SearchError {
                return .failure(error)
            } catch {
                // WebSearchService.search lets the errors of its injected
                // HTTPTransport (offline, TLS, the request's 12 s timeout)
                // through unwrapped, so every transport failure lands here;
                // keep the message in the typed .network bucket the switch
                // below covers.
                return .failure(.network(error.localizedDescription))
            }
        }
    }

    private func searchResults(
        _ results: [WebSearchService.Result],
        query q: String,
        intent: WebSearchService.Intent,
        elapsed: String
    ) -> FactValue {
        if results.isEmpty {
            debugLog("[WebSearch] zero results in \(elapsed)s, intent=\(intent.rawValue)")
            return .missing(
                reason: .notRecorded,
                detail: "no results from \(intent.rawValue) domains for query '\(q)' — broaden the query or try a different intent"
            )
        }
        debugLog("[WebSearch] OK \(results.count) results in \(elapsed)s, intent=\(intent.rawValue)")
        return .record([
            "query": .string(q),
            "intent": .string(intent.rawValue),
            "result_count": .integer(results.count),
            "results": .list(results.map { searchResultRecord($0) })
        ])
    }

    private func searchResultRecord(_ r: WebSearchService.Result) -> FactValue {
        .record([
            "title": .string(r.title),
            "url": .string(r.url),
            "snippet": .string(r.content),
            "score": .double(r.score),
            "published_date": .from(r.publishedDate)
        ])
    }

    @MainActor private func searchFailure(_ error: WebSearchService.SearchError, elapsed: String) -> FactValue {
        if case let .queryRefused(refusal) = error {
            debugLog("[WebSearch] REFUSED query holding a \(refusal.logLabel) in \(elapsed)s")
        } else {
            debugLog("[WebSearch] FAIL in \(elapsed)s: \(error.errorDescription ?? "unknown")", level: .warning)
        }
        let note = Self.failureNote(error)
        return .missing(reason: note.reason, detail: note.detail)
    }

    /// Why a search failed, and what the model is told.
    static func failureNote(_ error: WebSearchService.SearchError) -> (reason: MissingReason, detail: String) {
        switch error {
        case .notEnabled: (.notRecorded, switchedOffDetail)
        case .noRoute: (.notRecorded, noRouteDetail)
        case .rateLimited: (.rateLimited, "web search rate limit hit — try again in a moment")
        case let .claudeRefused(status, message): (.notRecorded, claudeRefusedDetail(status: status, message: message))
        case let .network(s): (.internalError, "web search network error: \(s)")
        case let .decode(s): (.internalError, "web search response decode error: \(s)")
        case let .queryRefused(refusal): (.invalidParameter, refusal.modelNote)
        }
    }

    /// What the model is told when a search route exists and the setting is
    /// off.
    private static let switchedOffDetail =
        "web search is switched off: tell the user to switch on 'Allow web search' in Settings → Flo → Web Search"

    /// What the model is told when no search route exists, whatever the
    /// setting: no Tavily key, and no Claude key Claude may be sent a
    /// request with.
    private static let noRouteDetail =
        "web search needs the user's own Tavily API key, or Claude set up with their Claude key and its data-sharing notice accepted: tell them to add either in Settings → Flo and switch on 'Allow web search' under Web Search"

    /// What the model is told when Anthropic refuses the search made with
    /// the user's Claude key: Anthropic's reason, and that a Tavily key lets
    /// Flo search without it.
    static func claudeRefusedDetail(status: Int, message: String?) -> String {
        let reason = message.map { "Anthropic said: \($0)" } ?? "Anthropic gave no reason"
        return "Anthropic refused the web search made with the user's Claude key (HTTP \(status); \(reason)). "
            + "Tell them what Anthropic said, and that a Tavily API key, added in Settings → Flo → Web Search, lets Flo search without it"
    }

    private static let webSearchDescription = """
    [ACTION] Search the web for authoritative sources, via Tavily or, without a Tavily key, Anthropic's search with the user's Claude key. Use ONLY when the on-device fact catalog can't answer the question (e.g. recent research, manufacturer firmware, hardware specs you don't already have). SIX \
    rules: (1) results are reference material, NOT medical advice — never synthesise a new training/diet/medication protocol from them; (2) MEDICAL TREATMENTS — do NOT use web search to research medications, supplements, vaccines, \
    or medical interventions, and never synthesise a dosing protocol or personal recommendation from any result. General mechanism-level discussion is governed by the system prompt's MEDICAL BOUNDARY section (information, not \
    prescription); this tool is for training-science, hardware, and research-methodology sources, not pharmacology. If the user wants to know whether or how much of a substance to take — a personal-prescription question — don't \
    search it; decline and suggest their doctor or pharmacist; (3) ALWAYS cite the source URL alongside any fact you quote so the user can verify; (4) prefer the user's own data (other facts) over web results when both are available; \
    (5) the AFib / arrhythmia / symptom-triage refusal in the system prompt's MEDICAL BOUNDARY section overrides any search result — if the user's question crosses that line, do not call this tool; (6) never put the user's own numbers, \
    dates, age or sex in the query — search the general question and compare the results with their data yourself; a query with a digit, a number word, an ordinal, an age band ('forties', 'teenager') or a word for a \
    sex or a sex-specific life stage ('women', 'pregnancy', 'menopause') is refused, and when one is, tell the user in one sentence that Emuqu kept their details out of the search. The `intent` parameter constrains \
    which domains are searched: 'research' (default — peer-reviewed + established training-science blogs), 'manufacturer' (Polar/Garmin/Stryd/etc. official docs), or 'general' (open web, only when neither fits).
    """
}
