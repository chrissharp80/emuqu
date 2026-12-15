import Foundation

// MARK: - Provider identity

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
}

// MARK: - Model option

/// One selectable model for a given provider.
/// Pricing is per million tokens; nil means free (e.g., Apple on-device).
struct ModelOption: Codable, Hashable, Identifiable, Sendable {
    let providerID: ProviderID
    let apiID: String
    let displayName: String
    let blurb: String // "Fast & cheap", "Best reasoning", etc.
    let contextWindow: Int // tokens
    let inputPricePerMTok: Decimal?
    let outputPricePerMTok: Decimal?
    let isDefault: Bool

    var id: String {
        "\(providerID.rawValue):\(apiID)"
    }
}

// MARK: - Chat turn

/// There are multiple AI mouths in the
/// app (chat tab, mid-workout voice triggers, voice-chat overlay,
/// daily Coach Report email). The user needs to know which one is
/// talking — at a glance via UI label, AND audibly when a voice
/// subsystem speaks. Each utterance carries its subsystem so the
/// rendering surface (bubble or TTS) can announce it.
enum AssistantSubsystem: String, Codable, Hashable {
    /// Main conversational chat (Flo tab). The user is actively
    /// talking with the assistant.
    case coach
    /// Mid-workout observational trigger announcements, fired by
    /// WorkoutTriggerEngine and dispatched via WorkoutVoiceCoach.
    /// One-way; the user isn't asking a question, the system is
    /// surfacing an observation.
    case workoutVoiceCoach
    /// Bidirectional voice-chat overlay (Talk button + AirPods).
    /// Same model + history as the chat tab, but the speech path is
    /// the user's only interface.
    case voiceConversation
    /// Daily / Coach Report email content.
    case coachReport

    /// English identity of the subsystem. `ChatBubble` shows it as-is for
    /// Flo (a name, not translated) and a localized chip name for the
    /// others; the voice subsystems speak `voiceAnnouncement`.
    ///
    /// Naming: the main conversational AI is "Flo"; the
    /// mid-workout observational trigger keeps "Coach" so the user
    /// can audibly distinguish them ("Flo here vs Coach here"). The
    /// auto-generated email also goes out as a Flo Report.
    var displayName: String {
        switch self {
        case .coach: "Flo"
        case .workoutVoiceCoach: "Coach"
        case .voiceConversation: "Flo"
        case .coachReport: "Flo Report"
        }
    }

    /// SF Symbol glyph for the subsystem chip.
    var glyph: String {
        switch self {
        case .coach: "sparkles"
        case .workoutVoiceCoach: "figure.run.circle.fill"
        case .voiceConversation: "waveform"
        case .coachReport: "envelope.fill"
        }
    }

    /// Audible self-announcement spoken on the first utterance of each
    /// session by the voice subsystems. Plain English, no honorifics —
    /// the goal is to set the user's expectation of who's about to
    /// talk, not to be cute. Subsequent utterances within the same
    /// session skip the prefix.
    var voiceAnnouncement: String {
        switch self {
        case .coach: String(localized: "Flo here.", bundle: LanguageManager.appBundle)
        case .workoutVoiceCoach: String(localized: "Coach here.", bundle: LanguageManager.appBundle)
        case .voiceConversation: String(localized: "Flo here.", bundle: LanguageManager.appBundle)
        case .coachReport: String(localized: "Flo Report.", bundle: LanguageManager.appBundle)
        }
    }
}

struct ChatTurn: Codable, Identifiable, Hashable, Sendable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    var text: String
    let createdAt: Date
    /// Provider that produced this turn (assistant turns only). Lets the UI
    /// show which model said what when the user switches mid-conversation.
    /// `var`, not `let`, so the chat layer can rewrite
    /// these fields after a fallback or escalation answers from a
    /// different provider than the one originally selected. Without
    /// this the bubble's "Apple Intelligence" badge stays even when
    /// Claude actually answered. The displayed provider must match
    /// what produced the visible text.
    var providerID: ProviderID?
    var modelID: String?
    /// Which AI subsystem produced this turn. Defaults to `.coach` for
    /// turns generated by the main chat pipeline; voice-coach lines and
    /// auto-report drafts mark themselves explicitly.
    let subsystem: AssistantSubsystem?
    /// Abstract routing tier used for this turn (1=Quick,
    /// 2=Auto-cloud, 3=Deep). Stored as a raw Int so the spec's tier
    /// identity survives even if the provider/model later change. nil
    /// for turns saved without a tier and for
    /// Manual-mode turns where tiers don't apply.
    let routedTierRaw: Int?

    /// Whether this turn may ever leave the device.
    ///
    /// `MedicalQueryGuard` refuses a medical question
    /// without contacting a provider, and SECURITY.md promises such questions
    /// never reach the network. If the refused turn were persisted like any
    /// other, the NEXT ordinary message would assemble it into the outbound
    /// history and send it to the hosted provider — the guard would prevent
    /// one request and the transcript would leak it on the following one.
    ///
    /// A flag on the turn rather than a filter at the send site because there
    /// is more than one send site — history assembly, summarisation, and any
    /// future export — and a policy that has to be re-applied at each is a
    /// policy that will be missed at one. The data carries its own rule.
    ///
    /// Defaults to `false` and decodes to `false` when absent, so transcripts
    /// written before this existed still load. Those turns predate the guard's
    /// persistence path or were already sent; marking them retroactively would
    /// be a claim this cannot support.
    var localOnly: Bool = false

    /// Whether this reply's stream failed after some of its text was shown.
    ///
    /// The text the user saw stays in the bubble, with a note that the reply
    /// is incomplete, so after a relaunch it still reads as cut off rather
    /// than as a finished answer. History assembly (`truncateForSend`) leaves
    /// it out of the next request, so a model is never told it gave this
    /// fragment as a complete reply. A reply the user stopped is not marked.
    ///
    /// Decodes to `false` when absent: transcripts written before this
    /// existed carry no record of how their replies ended.
    var incomplete: Bool = false

    /// The question the app showed under this reply for a change the
    /// assistant asked to make (`AssistantActionConfirmations.showPending`).
    /// The app wrote it, not the model, and the user's "yes" confirms only
    /// when it is sent directly under it. Absent on every other turn.
    var confirmationPrompt: String?

    /// Messages to send with a tap, under a reply the app wrote from the
    /// records (`RecordConversation`). Never sent to a provider.
    var suggestions: [ReplySuggestion]?

    /// Context this reply was produced with that not every provider may see,
    /// or nil when every provider may see all of it.
    ///
    /// A reply can quote what its model was given: Apple's on-device model is
    /// given the street the user is on at any time, a cloud provider only
    /// during a workout. Saved as an ordinary turn, the reply would carry the
    /// street to a cloud provider in a later turn's history, in a summary, or
    /// in a fact taken from it. The mark travels with the turn so every path
    /// that sends turn text applies one rule (`maySend(to:)`,
    /// `maySendToEveryProvider`). Absent decodes as nil: a turn saved before
    /// this existed carries no record of its context.
    var sensitivity: TurnSensitivity?

    /// Whether this turn may go to `provider` as history: it may leave the
    /// device, and `provider` may see every context it was produced with.
    func maySend(to provider: ProviderID) -> Bool {
        !localOnly && sensitivity.map { $0.allows(provider) } != false
    }

    /// Whether every provider may see this turn. What is built from turn text
    /// and then sent to whichever provider answers next (the conversation
    /// summary, memory facts taken from a reply) takes only these turns.
    var maySendToEveryProvider: Bool {
        !localOnly && sensitivity == nil
    }

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        providerID: ProviderID? = nil,
        modelID: String? = nil,
        subsystem: AssistantSubsystem? = nil,
        routedTierRaw: Int? = nil,
        localOnly: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.providerID = providerID
        self.modelID = modelID
        self.subsystem = subsystem
        self.routedTierRaw = routedTierRaw
        self.localOnly = localOnly
    }

    /// Decoded by hand so a missing `localOnly` or `incomplete` means `false`
    /// rather than a decode failure.
    ///
    /// A default value on a stored property does NOT make Swift's synthesised
    /// `Codable` tolerate a missing key — the synthesised decoder still
    /// requires it, so every transcript saved without the field would fail to
    /// decode, taking the user's entire chat history with it on upgrade.
    /// `LocalOnlyTurnTests.testTranscriptsWrittenBeforeTheFieldDecodeAsSendable`
    /// covers it.
    ///
    /// Absent means sendable, deliberately. Those turns predate the exposure
    /// policy; marking them local-only retroactively would assert something
    /// about their history that is not known.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        providerID = try container.decodeIfPresent(ProviderID.self, forKey: .providerID)
        modelID = try container.decodeIfPresent(String.self, forKey: .modelID)
        subsystem = try container.decodeIfPresent(AssistantSubsystem.self, forKey: .subsystem)
        routedTierRaw = try container.decodeIfPresent(Int.self, forKey: .routedTierRaw)
        localOnly = try container.decodeIfPresent(Bool.self, forKey: .localOnly) ?? false
        incomplete = try container.decodeIfPresent(Bool.self, forKey: .incomplete) ?? false
        confirmationPrompt = try container.decodeIfPresent(String.self, forKey: .confirmationPrompt)
        suggestions = try container.decodeIfPresent([ReplySuggestion].self, forKey: .suggestions)
        sensitivity = try container.decodeIfPresent(TurnSensitivity.self, forKey: .sensitivity)
    }
}

/// Context that only some providers may be given, and so only some may see in
/// a reply produced with it (`ChatTurn.sensitivity`).
enum TurnSensitivity: String, Codable, Hashable, Sendable {
    /// The street, area and heading of the user outside an active workout.
    /// Apple's on-device render carries it at any time; ProviderConsentSheet
    /// tells the user a cloud provider gets the street name during a workout
    /// only.
    case ambientLocation

    /// Whether `provider` may be given this context.
    func allows(_ provider: ProviderID) -> Bool {
        switch self {
        case .ambientLocation: provider == .apple
        }
    }
}

// MARK: - Tool use

/// Declarative tool schema presented to the model. One per FactEntry in the
/// Fact Catalog. Serialised deterministically (sorted by name, stable keys)
/// before being sent so the provider's prompt cache hits every turn.
struct ToolSpec: Hashable, Codable, Sendable {
    let name: String              // Tool name, e.g. "session_by_date"
    let description: String       // Human-readable; the model reads this
    let inputSchema: InputSchema

    struct InputSchema: Hashable, Codable {
        let type: String // always "object" for top-level
        let properties: [String: Property]
        let required: [String]

        init(properties: [String: Property] = [:], required: [String] = []) {
            type = "object"
            self.properties = properties
            self.required = required
        }
    }

    struct Property: Hashable, Codable {
        let type: String        // "string", "integer", "number", "boolean"
        let description: String
    }
}

/// A completed tool round-trip: the tool_use the model emitted, plus the
/// resolved result JSON we sent back. Carried across provider calls so the
/// continuation request includes the full exchange history.
struct ToolExchange: Hashable, Sendable {
    let toolUseID: String
    let toolName: String
    let inputJSON: String   // as emitted by the model
    let resultJSON: String  // serialised FactValue
}

// MARK: - Stream events

/// Discrete events a provider emits while streaming a response.
enum AIStreamEvent: Sendable {
    case textDelta(String)
    /// The model requested a tool call. `inputJSON` is the complete args
    /// object as a JSON string. Providers accumulate partial input deltas
    /// internally and emit this event only once per call, fully formed: a
    /// call whose arguments do not parse as a JSON object is never emitted,
    /// and the stream throws instead.
    case toolUse(id: String, name: String, inputJSON: String)
    /// Text a provider's server-side tool returned, which the reply may
    /// quote: Anthropic's web search gives each citation's cited text and
    /// each result's title. Not shown; the turn's number check reads it as
    /// data the model was given (`ReplyNumberGrounding`).
    case serverToolResult(String)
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

// MARK: - API key redaction

/// Remove anything that looks like an API key from an arbitrary string
/// (usually an HTTP response body we're about to log / surface). Providers
/// occasionally echo part of the request back in an error body; if that
/// string ever includes an `Authorization:` header or a raw key prefix,
/// this scrub keeps it out of logs + UI. The redaction is intentionally
/// conservative — broad regex, fail-safe.
func redactAPIKeys(_ text: String) -> String {
    var scrubbed = text
    let patterns = [
        #"sk-ant-[A-Za-z0-9_-]{20,}"#,   // Anthropic
        #"sk-(?:proj-)?[A-Za-z0-9_-]{20,}"#,  // OpenAI (incl. project keys)
        #"AIza[A-Za-z0-9_-]{20,}"#,      // Google / Gemini
        #"xai-[A-Za-z0-9_-]{20,}"#,      // xAI (Grok)
        #"Bearer\s+[A-Za-z0-9._-]{20,}"#,
        #"(?i)authorization:\s*[^\s\"']+"#,
        #"(?i)x-api-key:\s*[^\s\"']+"#,
        #"(?i)x-goog-api-key:\s*[^\s\"']+"#
    ]
    for pattern in patterns {
        scrubbed = scrubbed.replacingOccurrences(
            of: pattern, with: "[redacted]", options: .regularExpression
        )
    }
    return scrubbed
}

// MARK: - Errors

enum AIProviderError: LocalizedError {
    case missingKey(ProviderID)
    case unsupportedOS(required: String)
    case guardrailViolation
    case rateLimited
    /// Apple's on-device model rate limited the app and takes no request
    /// before `until` (`AppleModelPause`).
    case applePaused(until: Date)
    case authFailed
    case network(String)
    case invalidResponse(String)
    case modelUnavailable(String)
    /// The provider turned the request down because the API key's
    /// account has no credit left (see `ProviderAccountReply`).
    case outOfCredit(ProviderID)
    case cancelled
    case unknown(String)
    /// A cloud provider's safety system stopped the reply: Gemini's safety
    /// finish reasons, the OpenAI-compatible `content_filter`, Anthropic's
    /// `refusal`. `reason` is the vendor's stop reason, kept for the log.
    /// Like Apple's guardrail, it is shown as it is and never handed to
    /// another provider.
    case blockedReply(provider: ProviderID, reason: String)
    /// The provider has no data-sharing consent at the moment a request
    /// was about to leave: the user withdrew it during the turn, or it was
    /// never given. Nothing was sent, and no other provider is tried.
    case consentWithdrawn(ProviderID)
    /// Apple Intelligence asked for `web_search` before any of its reply was
    /// shown, and the turn may move to a consented cloud model that can
    /// search (`AppleToolDispatcher`). The chat runs the turn on that model
    /// (`AssistantTurnRouter.escalateForWebSearch`) instead of handing it to
    /// the failure fallback chain, so it is not `isFallbackable`.
    case needsWebSearch

    /// True when this error came from Apple Intelligence's safety
    /// filter. A refusal is shown to the user as it is and never re-sent
    /// to another provider: the Foundation Models acceptable-use terms
    /// forbid circumventing the framework's guardrails. Currently only
    /// `.guardrailViolation` qualifies.
    var isAppleGuardrail: Bool {
        if case .guardrailViolation = self { return true }
        return false
    }

    /// True for a cloud vendor's safety stop (`.blockedReply`). The
    /// fallback chain stops on it instead of trying the next vendor.
    var isBlockedReply: Bool {
        if case .blockedReply = self { return true }
        return false
    }

    /// True when this error is something the user can
    /// reasonably expect another provider to handle. Auth / credit /
    /// rate-limit / model-not-found / network failures all qualify
    /// (the issue is with the provider, not the request). Cancellation,
    /// guardrail violations and blocked replies don't (cancellation is
    /// intentional; a safety refusal, Apple's or a cloud vendor's, stands
    /// and is not routed around). Used by the
    /// generic fallback chain in `AssistantViewModel.send`.
    var isFallbackable: Bool {
        switch self {
        case .missingKey, .authFailed, .rateLimited, .applePaused, .network, .modelUnavailable, .outOfCredit:
            return true
        case .invalidResponse, .unsupportedOS, .unknown:
            // These could go either way; treat as fallbackable so
            // a single provider misconfiguration doesn't dead-end
            // the chat. If the same error comes back from all
            // fallbacks, the user sees the original.
            return true
        case .guardrailViolation, .blockedReply, .cancelled, .consentWithdrawn, .needsWebSearch:
            return false
        }
    }

    /// What Flo says when Apple's model has paused the app: when to ask
    /// again, and how to avoid the pause.
    static func applePausedMessage(until: Date) -> String {
        let time = until.formatted(date: .omitted, time: .shortened)
        return String(
            localized: "Apple has paused its on-device model for Flo until \(time). With the phone locked or a workout running, Apple limits how many questions it answers in a row. Ask again then, keep the screen on, or add your own AI key in Settings → Flo.",
            bundle: LanguageManager.appBundle
        )
    }

    private static var guardrailMessage: String {
        String(
            localized: "Apple Intelligence declined to answer this. Try asking it another way.",
            bundle: LanguageManager.appBundle
        )
    }

    var errorDescription: String? {
        let bundle = LanguageManager.appBundle
        return switch self {
        case let .missingKey(p): String(localized: "No \(p.vendorName) API key set. Add one in Settings → Flo.", bundle: bundle)
        case let .unsupportedOS(req): String(localized: "This model requires \(req).", bundle: bundle)
        case .guardrailViolation: Self.guardrailMessage
        case .rateLimited: String(localized: "Rate limited. Wait a moment and try again.", bundle: bundle)
        case let .applePaused(until): Self.applePausedMessage(until: until)
        case .authFailed: String(localized: "Authentication failed. Check your API key in Settings → Flo.", bundle: bundle)
        case let .network(msg): String(localized: "Network error: \(msg)", bundle: bundle)
        case let .invalidResponse(msg): Self.vendorText(msg) { String(localized: "Unexpected response: \(msg)", bundle: bundle) }
        case let .modelUnavailable(msg): Self.vendorText(msg) { msg }
        case let .outOfCredit(p): Self.outOfCreditMessage(p)
        case .cancelled: String(localized: "Request cancelled.", bundle: bundle)
        case let .blockedReply(provider, _):
            String(localized: "\(provider.displayName) declined to answer this. Try asking it another way.", bundle: bundle)
        case let .unknown(msg): Self.vendorText(msg) { msg }
        case let .consentWithdrawn(provider):
            String(localized: "Sharing with \(provider.displayName) is off, so nothing more was sent to it.", bundle: bundle)
        case .needsWebSearch: String(localized: "Apple Intelligence couldn't answer that. Try again, or ask it another way.", bundle: bundle)
        }
    }

    private static func outOfCreditMessage(_ provider: ProviderID) -> String {
        String(
            localized: "\(provider.vendorName) declined the request because this API key has no credit left. Check the account, then try again.",
            bundle: LanguageManager.appBundle
        )
    }

    /// Text that came from the provider is shown as it is, unless it
    /// points the user at a purchase ("add funds", a billing page); that
    /// is replaced by a neutral sentence so the app never directs the
    /// user to an outside payment (App Store guideline 3.1.1).
    private static func vendorText(_ raw: String, shown: () -> String) -> String {
        guard ProviderAccountReply.carriesPurchasePrompt(raw) else { return shown() }
        return String(
            localized: "The AI provider declined the request because of this API key's account. Check the account, then try again.",
            bundle: LanguageManager.appBundle
        )
    }
}

// MARK: - Account and billing replies

/// Recognises provider error bodies that are about the API key's account
/// balance rather than the request itself. The app never relays a
/// vendor's purchase call to action (App Store guideline 3.1.1): a credit
/// failure becomes `AIProviderError.outOfCredit`, and any other vendor
/// text that carries a purchase prompt is replaced before it is shown.
enum ProviderAccountReply {
    /// Phrases the vendors use when the account has no credit left:
    /// Anthropic "Your credit balance is too low", OpenAI
    /// `insufficient_quota`, DeepSeek "Insufficient Balance", xAI "doesn't
    /// have any credits" / "used all available credits".
    private static let creditMarkers = [
        "credit balance is too low", "insufficient_credit", "insufficient_quota",
        "insufficient quota", "insufficient balance", "any credits",
        "available credits", "out of credits", "spending limit"
    ]

    /// Words that only appear in a vendor message when it sends the user
    /// to pay or to a billing page.
    private static let purchaseMarkers = [
        "billing", "add funds", "purchase", "payment", "top up", "top-up",
        "buy credits", "upgrade your plan", "plans & billing", "recharge"
    ]

    /// True when the failure means the key's account has no credit left.
    /// HTTP 402 (Payment Required) always means that.
    static func isCreditExhausted(status: Int, body: String) -> Bool {
        if status == 402 { return true }
        let lower = body.lowercased()
        return creditMarkers.contains { lower.contains($0) }
    }

    /// True when the text points the user at a purchase or billing page.
    static func carriesPurchasePrompt(_ text: String) -> Bool {
        let lower = text.lowercased()
        return purchaseMarkers.contains { lower.contains($0) }
    }
}

// MARK: - Shared HTTP plumbing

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
    static let streamSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.allowsCellularAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.httpMaximumConnectionsPerHost = 4
        // No URLCache — these are POSTs against a per-request body
        // anyway. Saves disk + memory.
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

// MARK: - AnyJSON

/// Tiny encodable wrapper so a provider can re-encode an already-decoded JSON
/// object dictionary (from the model's tool-call arguments string) without
/// losing structure. Handles strings, numbers, bools, arrays, and nested
/// dicts — everything `JSONSerialization` can hand back — and emits them via
/// Codable so `JSONEncoder`'s `.sortedKeys` handles nested dicts uniformly.
/// Shared by the Anthropic and Gemini request bodies.
struct AnyJSON: Encodable {
    let value: Any
    init(_ value: Any) { self.value = value }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch value {
        // First: `JSONSerialization` hands `true` back as an NSNumber, which
        // `as Int` also accepts, so a bool would replay as `1`.
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): try c.encode(n.boolValue)
        case let s as String: try c.encode(s)
        case let i as Int: try c.encode(i)
        case let d as Double: try c.encode(d)
        case let b as Bool: try c.encode(b)
        case let arr as [Any]: try c.encode(arr.map(AnyJSON.init))
        case let dict as [String: Any]:
            try c.encode(dict.mapValues(AnyJSON.init))
        case is NSNull: try c.encodeNil()
        default: try c.encodeNil()
        }
    }
}

/// The services an AI provider reads, and nothing else. The registry builds
/// every provider with one; each accessor resolves on use, as the
/// container's do.
struct AIProviderServices: Sendable {
    private let container: AppDependencies

    init(_ container: AppDependencies) { self.container = container }

    var apiKeyStore: APIKeyStore { container.providers.apiKeyStore }
    var appleIntelligenceStatus: AppleIntelligenceStatus { container.providers.appleIntelligenceStatus }
    @MainActor
    var appleToolDispatcher: AppleToolDispatcher { container.providers.appleToolDispatcher }
    var keyboardPerfSignpost: KeyboardPerfSignpost { container.app.keyboardPerfSignpost }
    var liveWorkoutBroker: LiveWorkoutBroker { container.assistant.liveWorkoutBroker }
    var settingsManager: SettingsManager { container.app.settingsManager }
    @MainActor
    var providerConsentTracker: ProviderConsentTracker { container.providers.providerConsentTracker }
    @MainActor
    var providerRegistry: ProviderRegistry { container.providers.providerRegistry }

    /// Whether `provider` may receive a request now: the AI Assistant is on,
    /// and the provider has data-sharing consent and is not switched off in
    /// Settings → Flo.
    @MainActor
    func maySend(to provider: ProviderID) -> Bool {
        settingsManager.settings.enableAIAssistant
            && !providerConsentTracker.requiresConsent(provider) && providerRegistry.isEnabled(provider)
    }
}
