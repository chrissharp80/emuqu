// The session cache: one LanguageModelSession reused across chat turns while it
// still fits, and how a turn's plan leases a session from it.

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

extension AppleFoundationProvider {
    // Session cache. The on-device Apple Foundation Model
    // pays a non-trivial warmup cost when a fresh `LanguageModelSession`
    // is created (instructions get tokenised, KV cache primed). Building
    // a new session on every `send` would be the dominant source of perceived
    // slowness for "ask the AI" → "answer arrives" latency, especially
    // for follow-up questions where the user expects snappy turn-taking.
    //
    // The cache reuses one session across multiple sends as long as the
    // `instructions` haven't materially changed (the per-minute clock lines
    // `now_iso` and `local_date` are stripped before the equality check),
    // the tool set is the same, the previous reply came from this provider,
    // we haven't exceeded `maxTurnsPerSession`, and the session's ledger
    // (`AppleContextCompactor.SessionLedger`) says the follow-up still fits
    // the 4K window beside everything the session already holds. A reused
    // session is sent the current time with the user's message (see
    // `prompt(from:isFresh:)`). Otherwise the cache starts a fresh session,
    // which is sent the compacted transcript. A failed send drops the session.
    //
    // Only chat turns use the cache. A send whose prompt was not composed by
    // `AssistantSystemPrompt` (the summarizer, fact extraction, a voice
    // interjection: their own one-line prompts, no cache marker, no tools)
    // runs on a one-off session, so it neither replaces the chat's cached
    // session nor touches the tool dispatcher a chat turn may be using.
    #if canImport(FoundationModels)
        /// What a send asks of the session cache.
        @available(iOS 26, *)
        struct SessionRequest {
            let instructions: String
            let tools: [any Tool]
            let toolCatalogHash: String
            /// Turns in the transcript a fresh session would be sent.
            let conversationLength: Int
            /// The question and Apple reply just before the new question,
            /// as the chat holds them; nil when there is none.
            let previousExchange: AppleExchange?
            /// Estimated tokens of the instructions and tool descriptions.
            let prefixTokens: Int
            /// Estimated tokens of the prompt a reused session would be sent.
            let followUpPromptTokens: Int
            let perCallCap: Int
        }

        /// The session a send uses. `followUpToolBudget` is what tool calls
        /// and results may take on a reused session; nil on a fresh one,
        /// whose budget comes from the turn plan.
        @available(iOS 26, *)
        struct SessionLease {
            let session: LanguageModelSession
            let isFresh: Bool
            let followUpToolBudget: Int?
        }

        @available(iOS 26, *)
        actor SessionCache {
            static let maxTurnsPerSession = 20
            private static let volatileLinePrefixes = ["- now_iso:", "- local_date:"]

            private var session: LanguageModelSession?
            private var instructionsSignature: String = ""
            private var toolSignature: String = ""
            private var turnsSinceCreation: Int = 0
            private var ledger = AppleContextCompactor.SessionLedger(prefixTokens: 0)
            /// The question the cached session last answered and the reply it
            /// generated. Nil until it has answered one.
            private var lastExchange: AppleExchange?

            /// A session for the request. When the lease is fresh the caller
            /// must send the compacted transcript so the new session learns
            /// the prior turns. When it is reused, the caller sends ONLY the
            /// latest user message, the existing session already remembers
            /// everything, and tool results get `followUpToolBudget`.
            ///
            /// The tools flow through to `LanguageModelSession(tools:)` at
            /// construction time, and their hash is part of the signature, so
            /// a tool-list change starts a fresh session.
            ///
            /// The session is reused only when the conversation still ends the
            /// way the session remembers it: the exchange before the new
            /// question is the one it last answered, word for word. Not when
            /// another provider answered it (Auto routing), when the reply was
            /// regenerated (the session still holds the discarded answer and
            /// would be asked the same question again), or when the reply
            /// was changed after it was generated (the output perimeter or
            /// the number check rewrote it, or the cap trimmed it): a fresh
            /// session is sent the transcript as the user sees it.
            func lease(for request: SessionRequest) -> SessionLease {
                let budget = ledger.followUpToolBudget(
                    promptTokens: request.followUpPromptTokens, perCallCap: request.perCallCap
                )
                if let existing = session, let budget, canReuse(for: request) {
                    turnsSinceCreation += 1
                    return SessionLease(session: existing, isFresh: false, followUpToolBudget: budget)
                }
                if session != nil, budget == nil, canReuse(for: request) {
                    debugLog("[AppleFoundation] sessionCache: ~\(ledger.usedTokens) tokens held; starting a fresh session for the follow-up")
                }
                return SessionLease(session: adopt(request), isFresh: true, followUpToolBudget: nil)
            }

            /// Charges a finished turn to the ledger of the session that ran
            /// it, if that session is still the cached one.
            /// `exchange` is the question the turn answered and the reply it
            /// generated, which the next lease compares with the chat.
            func record(
                _ used: LanguageModelSession, promptTokens: Int, toolTokens: Int, replyTokens: Int,
                exchange: AppleExchange?
            ) {
                guard used === session else { return }
                ledger.charge(promptTokens: promptTokens, toolTokens: toolTokens, replyTokens: replyTokens)
                lastExchange = exchange
            }

            /// Whether everything but the window allows reusing the session.
            private func canReuse(for request: SessionRequest) -> Bool {
                Self.signature(of: request.instructions) == instructionsSignature
                    && request.toolCatalogHash == toolSignature
                    && turnsSinceCreation < Self.maxTurnsPerSession
                    && request.conversationLength > 1 // not the first message of a new thread
                    && request.previousExchange != nil
                    && request.previousExchange == lastExchange
            }

            /// Build a session and make it the cached one.
            ///
            /// Apple's `LanguageModelSession` accepts a variadic-collection
            /// `tools:` parameter at init time per WWDC25 session 248. An
            /// empty array is the toolless mode.
            private func adopt(_ request: SessionRequest) -> LanguageModelSession {
                let s = request.tools.isEmpty
                    ? LanguageModelSession(instructions: request.instructions)
                    : LanguageModelSession(tools: request.tools, instructions: request.instructions)
                session = s
                instructionsSignature = Self.signature(of: request.instructions)
                toolSignature = request.toolCatalogHash
                turnsSinceCreation = 1
                ledger = AppleContextCompactor.SessionLedger(prefixTokens: request.prefixTokens)
                lastExchange = nil
                return s
            }

            /// Drop the session entirely (after a failed send, whose
            /// transcript may be the reason it failed). The next
            /// `lease(for:)` call will create a fresh one.
            func invalidate() {
                session = nil
                instructionsSignature = ""
                turnsSinceCreation = 0
                ledger = AppleContextCompactor.SessionLedger(prefixTokens: 0)
                lastExchange = nil
            }

            /// Hash a signature that ignores volatile lines. Two calls
            /// 30 seconds apart with the same underlying app data should
            /// produce the same signature so the session reuses.
            private static func signature(of instructions: String) -> String {
                instructions
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { line in
                        // Drop the system prompt's clock lines, which change
                        // every minute. Other content already changes only
                        // when real app state changes (live workout, new
                        // archive entry) which IS a legitimate reason to
                        // rotate the session.
                        !volatileLinePrefixes.contains { line.hasPrefix($0) }
                    }
                    .joined(separator: "\n")
            }
        }

        @available(iOS 26, *)
        static let sharedCache = SessionCache()
    #endif

    #if canImport(FoundationModels)
        /// The session for the plan: the cached one for a chat turn, else a
        /// one-off session the cache never sees.
        @available(iOS 26, *)
        static func lease(for plan: TurnPlan, followUp: String) async -> SessionLease {
            guard plan.isChatTurn else {
                return SessionLease(session: LanguageModelSession(instructions: plan.instructions), isFresh: true, followUpToolBudget: nil)
            }
            return await sharedCache.lease(for: request(for: plan, followUp: followUp))
        }

        /// What the plan asks of the session cache. `followUp` is the prompt
        /// a reused session would be sent.
        @available(iOS 26, *)
        private static func request(for plan: TurnPlan, followUp: String) -> SessionRequest {
            SessionRequest(
                instructions: plan.instructions, tools: appleTools(for: plan.tools, services: plan.services),
                toolCatalogHash: hashToolCatalog(plan.tools), conversationLength: plan.transcript.count,
                previousExchange: plan.previousExchange,
                prefixTokens: plan.prefixTokens,
                followUpPromptTokens: AppleContextCompactor.estimateTokens(followUp),
                perCallCap: plan.allowance.perCallCap
            )
        }

        /// Wire the
        /// tool catalog through to `LanguageModelSession(tools:)`.
        /// Each `ToolSpec` becomes an `AppleToolAdapter` whose
        /// handler delegates to the `AppleToolDispatcher` in `services`,
        /// which reads the active `FactResolverRegistry` set by
        /// `AssistantViewModel.dispatch()` immediately before
        /// this send. An empty array means toolless mode (existing
        /// behaviour preserved when no tools are passed).
        @available(iOS 26, *)
        private static func appleTools(for tools: [ToolSpec], services: AIProviderServices) -> [any Tool] {
            tools.compactMap { spec in
                AppleToolCatalog.wrap(spec) { argsJSON in
                    try await services.appleToolDispatcher.dispatch(name: spec.name, argumentsJSON: argsJSON)
                }
            }
        }

        /// Hash the tool catalog so the SessionCache invalidates
        /// when the tool list changes (rare — happens once per app
        /// launch when the FactResolverRegistry is rebuilt). Uses
        /// the same JSON-sort discipline as the other cache layers:
        /// `[.sortedKeys]` keeps the hash stable across runs.
        @available(iOS 26, *)
        private static func hashToolCatalog(_ tools: [ToolSpec]) -> String {
            guard !tools.isEmpty else { return "empty" }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = attempt("appleFoundation.toolSchema.encode", { try encoder.encode(tools.sorted { $0.name < $1.name }) }) else {
                return "unknown"
            }
            return FactResolverRegistry.sha256Hex(data)
        }
    #endif
}
