import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

/// On-device Apple Intelligence (iOS 26+).
///
/// Free, private, runs locally on Apple-Intelligence-capable hardware.
/// Hard limits: ~4K token context window, content guardrails that may
/// refuse health-adjacent queries. Use `compactRender()` of `AssistantContext`
/// when calling this provider.
final class AppleFoundationProvider: AIProvider {
    // MARK: - Static catalog

    static let model = ModelOption(
        providerID: .apple,
        apiID: "apple.foundation.on-device",
        displayName: "Apple Intelligence",
        blurb: "On-device · free · private",
        contextWindow: 4096,
        inputPricePerMTok: nil,
        outputPricePerMTok: nil,
        isDefault: true
    )

    // MARK: - AIProvider conformance

    let id: ProviderID = .apple
    /// The settings, perf signposts and tool dispatcher this provider reads.
    let services: AIProviderServices

    init(services: AIProviderServices) {
        self.services = services
    }
    var availableModels: [ModelOption] {
        [Self.model]
    }

    var requiresKey: Bool {
        false
    }

    var isAvailable: Bool {
        // Wrapped in keyboard-perf signpost so the
        // trace shows whether `SystemLanguageModel.default.availability`
        // is being hit on hot render paths and how long it costs.
        // Cached inside ProviderRegistry, but other call sites bypass
        // the cache; this measures every actual call.
        services.keyboardPerfSignpost.interval("AppleFoundationProvider.isAvailable") {
            services.appleIntelligenceStatus == .available
        }
    }

    /// Best-effort warmup: build a throwaway session and call its
    /// `prewarm()` so the model's shared assets (weights, tokenizer) are
    /// resident by the time the user sends their first question. It is not
    /// the session `send` later uses: that one is built with the real
    /// instructions and tools, whose prefix is still processed on the first
    /// send. Idempotent — safe to call multiple times. Never blocks the
    /// caller; runs detached.
    static func prewarm() {
        #if canImport(FoundationModels)
            if #available(iOS 26, *) {
                guard SystemLanguageModel.default.availability == .available else { return }
                Task.detached(priority: .utility) {
                    let session = LanguageModelSession(instructions: "")
                    session.prewarm()
                    await QuestionSubjectModel.forAppleTools.prepare()
                }
            }
        #endif
    }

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
        private struct SessionRequest {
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
        private struct SessionLease {
            let session: LanguageModelSession
            let isFresh: Bool
            let followUpToolBudget: Int?
        }

        @available(iOS 26, *)
        private actor SessionCache {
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
        private static let sharedCache = SessionCache()
    #endif

    func send(
        messages: [ChatTurn],
        model _: ModelOption,
        contextRendered _: String,
        systemPrompt: String,
        tools: [ToolSpec],
        toolRounds _: [[ToolExchange]]
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        #if canImport(FoundationModels)
            if #available(iOS 26, *) {
                let services = services
                return ProviderStream.make { continuation in
                    try await Self.runTranslatingFailures(
                        services: services, messages: messages, systemPrompt: systemPrompt, tools: tools, continuation: continuation
                    )
                }
            }
        #endif
        return AsyncThrowingStream { continuation in
            continuation.finish(throwing: AIProviderError.unsupportedOS(required: "iOS 26 with Apple Intelligence"))
        }
    }

    #if canImport(FoundationModels)
        /// Run the turn for `ProviderStream`, which closes the stream: a
        /// cancellation stays a cancellation (`.cancelled` there) and any
        /// Foundation Models failure goes through `translate`. Either drops
        /// the cached session, which may hold part of a reply its ledger
        /// never saw.
        @available(iOS 26, *)
        private static func runTranslatingFailures(
            services: AIProviderServices,
            messages: [ChatTurn],
            systemPrompt: String,
            tools: [ToolSpec],
            continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
        ) async throws {
            if let reply = await recordReply(services: services, messages: messages, systemPrompt: systemPrompt) {
                try Task.checkCancellation()
                continuation.yield(.textDelta(reply))
                continuation.yield(.done)
                return
            }
            try throwIfPaused()
            do {
                try await runAttempts(
                    services: services, messages: messages, systemPrompt: systemPrompt, tools: tools, continuation: continuation
                )
            } catch is CancellationError {
                await sharedCache.invalidate()
                throw CancellationError()
            } catch {
                await sharedCache.invalidate()
                throw translate(error)
            }
        }
    #endif

    #if canImport(FoundationModels)
        /// The answer to a question about the user's records, which the app
        /// looked up and the model words; nil for any other message. While a
        /// workout is live only what can't mean it is answered here ("my
        /// recovery", not "my pace"), and the Help Center is left out.
        @available(iOS 26, *)
        private static func recordReply(services: AIProviderServices, messages: [ChatTurn], systemPrompt: String) async -> String? {
            guard systemPrompt.contains(AssistantSystemPrompt.Composed.cacheSplitMarker),
                  let asked = messages.lastIndex(where: { $0.role == .user }) else { return nil }
            let question = messages[asked].text
            let duringWorkout = services.liveWorkoutBroker.currentSnapshot() != nil
            guard let reply = await services.appleToolDispatcher.recordReply(to: question, in: Array(messages[...asked]), duringWorkout: duringWorkout) else {
                return duringWorkout ? nil : await helpReply(to: question, services: services)
            }
            let answer = reply.text
            guard reply.mayBeReworded, AppleModelPause.pausedUntil() == nil,
                  await MainActor.run(body: { AppleBackgroundAllowance.allowsSpareCall(to: .apple, duringWorkout: duringWorkout) })
            else { return answer }
            let instructions = "Reword the answer as a direct reply to the question, in one or two plain sentences. Keep every number, unit and date exactly as written. Add nothing."
            let worded = await sparingCall("AppleFoundationProvider.recordReply") {
                try await LanguageModelSession(instructions: instructions).respond(to: "Question: \(question)\nAnswer: \(answer)", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)).content
            }
            return worded.flatMap { RecordWording.keepsTheFacts($0, of: answer) ? $0 : nil } ?? answer
        }

        /// A general question answered from the Help Center's text, or nil when it isn't covered there.
        @available(iOS 26, *)
        private static func helpReply(to question: String, services: AIProviderServices) async -> String? {
            // iOS 27's model has twice the room, so it can weigh more articles.
            let articles = if #available(iOS 27, *) { SystemLanguageModel.default.contextSize >= 8_192 ? 4 : 2 } else { 2 }
            guard AppleModelPause.pausedUntil() == nil, let passage = await HelpPassage.passage(for: question, count: articles) else { return nil }
            let instructions = "Answer the question in one to three plain sentences, using only the Emuqu help text given with it. If the help text doesn't answer it, reply only: \(HelpPassage.notCovered)."
            let answer = await sparingCall("AppleFoundationProvider.helpReply") {
                try await LanguageModelSession(instructions: instructions).respond(to: "Help text:\n\(passage)\n\nQuestion: \(question)", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 200)).content
            }
            guard let answer, HelpPassage.supports(answer, passage: passage) else { return nil }
            await services.appleToolDispatcher.useHelpAnswer(answer)
            return answer
        }
    #endif

    /// The attempt to retry with after `attempt` overflowed Apple's window,
    /// or nil when there is none. A turn that has already called a tool that
    /// changes the user's data (`AssistantToolRunner.mutatingToolNames`) is
    /// not retried: the second attempt would make that call again.
    static func retryAfterOverflow(_ attempt: AppleContextCompactor.Attempt, ranMutatingTool: Bool) -> AppleContextCompactor.Attempt? {
        ranMutatingTool ? nil : attempt.afterOverflow
    }

    // MARK: - Private (iOS 26+)

    #if canImport(FoundationModels)
        /// Run the turn as `.full`; when that overflows Apple's window before
        /// any reply text reached the user, drop the session and run it once
        /// more as `.trimmed`. An overflow after text was shown is not retried:
        /// a second answer would be appended to the first. Nor is one after a
        /// tool changed the user's data (`retryAfterOverflow`).
        @available(iOS 26, *)
        private static func runAttempts(
            services: AIProviderServices,
            messages: [ChatTurn],
            systemPrompt: String,
            tools: [ToolSpec],
            continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
        ) async throws {
            var attempt = AppleContextCompactor.Attempt.full
            while let next = try await runAttempt(
                attempt, services: services, messages: messages, systemPrompt: systemPrompt, tools: tools,
                continuation: continuation
            ) {
                attempt = next
            }
        }

        /// One attempt. Returns the attempt to retry with after a context
        /// overflow, or nil when the turn finished.
        @available(iOS 26, *)
        private static func runAttempt(
            _ attempt: AppleContextCompactor.Attempt,
            services: AIProviderServices,
            messages: [ChatTurn],
            systemPrompt: String,
            tools: [ToolSpec],
            continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
        ) async throws -> AppleContextCompactor.Attempt? {
            do {
                let turnPlan = await makePlan(
                    services: services, messages: messages, systemPrompt: systemPrompt, tools: tools, attempt: attempt
                )
                try await runStream(turnPlan, continuation: continuation)
                return nil
            } catch where isContextOverflow(error) {
                let changed = await MainActor.run { services.appleToolDispatcher.ranMutatingTool }
                guard let next = retryAfterOverflow(attempt, ranMutatingTool: changed) else { throw error }
                debugLog("[AppleFoundation] context overflow on the \(attempt) attempt; retrying \(next) on a fresh session", level: .warning)
                await sharedCache.invalidate()
                return next
            }
        }

        /// Everything one attempt sends: the instructions, the tools that fit,
        /// the transcript, and what tool results may take.
        private struct TurnPlan {
            let instructions: String
            let tools: [ToolSpec]
            let transcript: [ChatTurn]
            let allowance: AppleContextCompactor.ToolOutputAllowance
            let toolTokens: Int
            /// Estimated tokens of the instructions and the tool descriptions.
            let prefixTokens: Int
            let allToolCount: Int
            /// A chat turn (its prompt was composed by `AssistantSystemPrompt`):
            /// it uses the session cache and the tool dispatcher. Anything else
            /// runs on a one-off session with no tools.
            let isChatTurn: Bool
            /// The exchange before the latest question, from the chat's
            /// history (not the compacted transcript, which may cut it).
            let previousExchange: AppleExchange?
            /// The latest question's turn id.
            let latestQuestionID: UUID?
            /// Where the tool dispatcher comes from.
            let services: AIProviderServices
        }

        /// The instructions are Apple's own short prompt rebuilt from the
        /// composed one (`AssistantSystemPrompt.appleInstructions`): the shared
        /// prompt alone overflows the 4K window. The composed prompt already
        /// carries the rendered data context under "# Current data", so
        /// `contextRendered` (the cloud live-state block, a subset of it) is
        /// not appended again. They are cut to what the device's window has
        /// left after the tools, the question, a tool result and the reply
        /// (`AppleContextCompactor.instructionRoom`), so no attempt is sent
        /// larger than the model can take.
        ///
        /// Verbatim compaction at 70% of Apple's 4K window. Without this,
        /// long voice sessions throw `.exceededContextWindowSize` on turn
        /// 12-15. CogCanvas (arxiv 2601.00821) reports verbatim deletion
        /// beats LLM-summary 19%→93% on fact-preservation in coaching dialog.
        /// The tool descriptions count against the same window: the tool set
        /// is cut to the attempt's `toolTokenBudget` and its size is added to
        /// the fixed prefix the compactor budgets around. Tool results get
        /// what is left after the reply's reserve (`toolOutputBudget`). These
        /// sizes hold for a fresh session; a reused one is sized from its
        /// ledger instead (`runStream`).
        @available(iOS 26, *)
        private static func makePlan(
            services: AIProviderServices,
            messages: [ChatTurn],
            systemPrompt: String,
            tools allTools: [ToolSpec],
            attempt: AppleContextCompactor.Attempt
        ) async -> TurnPlan {
            let composed = await MainActor.run {
                AssistantSystemPrompt.appleInstructions(fromComposed: systemPrompt, settings: services.settingsManager.settings)
            }
            let isChatTurn = systemPrompt.contains(AssistantSystemPrompt.Composed.cacheSplitMarker)
            let (tools, toolTokens) = await fittingTools(isChatTurn ? allTools : [], for: messages, budget: attempt.toolTokenBudget, services: services)
            let instructions = withLengthRule(composed, cap: instructionRoom(for: attempt, toolTokens: toolTokens, question: messages.last))
            let fixedTokens = AppleContextCompactor.estimateTokens(instructions) + toolTokens
            let transcript = attempt.keepsHistory
                ? AppleContextCompactor.compactedPromptInput(messages: messages, systemPromptTokens: fixedTokens)
                : Array(messages.suffix(1))
            let budget = AppleContextCompactor.toolOutputBudget(
                fixedTokens: fixedTokens, transcriptTokens: AppleContextCompactor.transcriptTokens(transcript)
            )
            let allowance = AppleContextCompactor.ToolOutputAllowance(remaining: budget, perCallCap: attempt.toolOutputCap)
            return TurnPlan(
                instructions: instructions, tools: tools, transcript: transcript,
                allowance: allowance, toolTokens: toolTokens, prefixTokens: fixedTokens, allToolCount: allTools.count,
                isChatTurn: isChatTurn, previousExchange: AppleExchange.before(latestQuestionIn: messages),
                latestQuestionID: messages.last { $0.role == .user }?.id, services: services
            )
        }

        /// What the device's window leaves the instructions of `attempt`.
        private static func instructionRoom(for attempt: AppleContextCompactor.Attempt, toolTokens: Int, question: ChatTurn?) -> Int {
            let questionTokens = AppleContextCompactor.estimateTokens(question?.text ?? "")
            return AppleContextCompactor.instructionRoom(for: attempt, toolTokens: toolTokens, questionTokens: questionTokens)
        }

        /// The composed instructions cut to `cap`, then the reply-length rule,
        /// which is kept whole whatever the cut.
        private static func withLengthRule(_ composed: String, cap: Int) -> String {
            let rule = AppleReplyTrimmer.lengthRule
            let room = cap == Int.max ? cap : cap - AppleContextCompactor.estimateTokens(rule) - 1
            let cut = AppleContextCompactor.truncate(composed, toTokens: room, note: AppleContextCompactor.instructionsCutNote)
            return cut + "\n\n" + rule
        }

        /// Leases a session, hands the tool-result allowance to the
        /// dispatcher (chat turns only), streams the reply, and charges the
        /// turn to the session's ledger. A fresh session gets the plan's
        /// transcript and allowance; a reused one gets the latest question and
        /// what its ledger has left.
        @available(iOS 26, *)
        private static func runStream(
            _ plan: TurnPlan,
            continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
        ) async throws {
            let followUp = prompt(from: plan.transcript, isFresh: false)
            let lease = await lease(for: plan, followUp: followUp)
            let promptText = lease.isFresh ? prompt(from: plan.transcript, isFresh: true) : followUp
            let allowance = lease.followUpToolBudget.map {
                AppleContextCompactor.ToolOutputAllowance(remaining: $0, perCallCap: plan.allowance.perCallCap)
            } ?? plan.allowance
            let tooling = await toolDispatcher(for: plan, allowance: allowance)
            let (budgeted, appState) = await budget(for: plan.services)
            debugLog("[AppleFoundation] session: \(plan.tools.count)/\(plan.allToolCount) tools ~\(plan.toolTokens) tokens, prefix ~\(plan.prefixTokens), tool results ≤\(allowance.remaining), isFresh=\(lease.isFresh), app=\(appState), \(budgeted ? "whole reply" : "streamed")")
            let reply = try await generate(lease.session, prompt: promptText, whole: budgeted, to: continuation, gate: tooling?.gate)
            let toolTokens = await tooling?.dispatcher.toolTokensSpent ?? 0
            await sharedCache.record(
                lease.session, promptTokens: AppleContextCompactor.estimateTokens(promptText),
                toolTokens: toolTokens, replyTokens: AppleContextCompactor.estimateTokens(reply),
                exchange: plan.latestQuestionID.map { AppleExchange(questionID: $0, reply: reply) }
            )
            continuation.yield(.done)
        }

        /// The session for the plan: the cached one for a chat turn, else a
        /// one-off session the cache never sees.
        @available(iOS 26, *)
        private static func lease(for plan: TurnPlan, followUp: String) async -> SessionLease {
            guard plan.isChatTurn else {
                return SessionLease(session: LanguageModelSession(instructions: plan.instructions), isFresh: true, followUpToolBudget: nil)
            }
            return await sharedCache.lease(for: request(for: plan, followUp: followUp))
        }

        /// The tool dispatcher, given this attempt's allowance, and the turn's
        /// reply gate, for a chat turn; nil for any other send, which has no
        /// tools and must not reset the call count or allowance of a chat turn
        /// in flight.
        @available(iOS 26, *)
        private static func toolDispatcher(
            for plan: TurnPlan,
            allowance: AppleContextCompactor.ToolOutputAllowance
        ) async -> (dispatcher: AppleToolDispatcher, gate: AppleReplyGate)? {
            guard plan.isChatTurn else { return nil }
            let services = plan.services
            let (dispatcher, gate) = await MainActor.run {
                (services.appleToolDispatcher, services.appleToolDispatcher.replyGate)
            }
            await dispatcher.setToolOutputAllowance(allowance)
            return (dispatcher, gate)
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

        /// Caps the reply at the reserve the turn budget keeps for it, so a
        /// long answer cannot run past the window after it began streaming.
        /// The instructions ask for answers well inside the cap
        /// (`AppleReplyTrimmer.lengthRule`); a reply that still reaches it
        /// ends at its last complete sentence (`AppleReplyRelay`).
        @available(iOS 26, *)
        static var replyOptions: GenerationOptions {
            GenerationOptions(maximumResponseTokens: AppleContextCompactor.responseReserve)
        }

        /// The tools most relevant to the question that fit `budget`, and
        /// their estimated token cost. The schema arrives in name order, so
        /// it is ranked against the latest user turn (plus the one before,
        /// for follow-ups like "and the night before?") first; the window
        /// holds only a few tool descriptions, and the first few by name
        /// would rarely be the ones the question needs. A question that names
        /// none of its tool's words gets that tool from `QuestionSubjectModel`,
        /// when that is sure. Not while a workout is live: "what's my pace"
        /// then means this workout, and the model only knows finished ones.
        /// Cloud-only tools (`CompactToolRouter.cloudOnlyToolNames`) are left out.
        @available(iOS 26, *)
        private static func fittingTools(
            _ allTools: [ToolSpec],
            for messages: [ChatTurn],
            budget: Int,
            services: AIProviderServices
        ) async -> (tools: [ToolSpec], tokens: Int) {
            let tools = allTools.filter { !CompactToolRouter.cloudOnlyToolNames.contains($0.name) }
            let fitting = { ToolRetriever.fitting($0, budget: budget, cost: AppleToolCatalog.estimatedTokens(for:)) }
            let byWords = ToolRetriever.ranked(for: relevanceQuery(from: messages), tools: tools)
            let question = messages.last { $0.role == .user }?.text ?? ""
            let workoutIsLive = services.liveWorkoutBroker.currentSnapshot() != nil
            let subject = tools.isEmpty || workoutIsLive ? nil : await QuestionSubjectModel.forAppleTools.certainSubject(of: question)
            return fitting(ToolRetriever.ranked(byWords, ensuring: subject) { fitting($0).tools })
        }

        /// The latest user message and the user message before it.
        private static func relevanceQuery(from messages: [ChatTurn]) -> String {
            let userTexts = messages.filter { $0.role == .user }.suffix(2).map(\.text)
            return userTexts.reversed().joined(separator: " ")
        }

        /// True for Foundation Models' context-window overflow, the one
        /// failure a smaller second attempt can fix.
        @available(iOS 26, *)
        private static func isContextOverflow(_ error: Error) -> Bool {
            AppleModelFailure(error) == .contextOverflow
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
            tools.map { spec in
                AppleToolCatalog.wrap(spec) { argsJSON in
                    try await services.appleToolDispatcher.dispatch(name: spec.name, argumentsJSON: argsJSON)
                }
            }
        }

        /// On a session-cache hit we send only the latest user turn — the
        /// session already remembers everything before it. On a miss we send
        /// the full transcript so the freshly-created session gets primed.
        ///
        /// A reused session keeps the instructions it was created with, whose
        /// clock lines can be hours old (the cache signature ignores them), so
        /// the turn carries the current time.
        private static func prompt(from messages: [ChatTurn], isFresh: Bool, now: Date = Date()) -> String {
            guard !isFresh else { return buildPrompt(from: messages) }
            let latest = messages.reversed().first(where: { $0.role == .user })?.text ?? ""
            let clock = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withInternetDateTime])
            return "(Current time: \(clock))\n\(latest)"
        }

        /// Apple emits cumulative snapshots — each event carries the full
        /// response so far. Pull the `.content` text out (NOT
        /// `String(describing:)`, which would dump the whole struct debug
        /// description) and hand it to `AppleReplyRelay`, which shows the
        /// reply a complete sentence or line at a time and, when the reply
        /// ran into the token cap, drops the unfinished last sentence.
        ///
        /// Returns the whole generated reply, which is what the session now
        /// holds. A failure after text was shown comes out as
        /// `FailedAfterOutput`, so `runAttempts` does not retry it.
        ///
        /// A chat turn's text passes through its `gate` first: once the turn
        /// escalated to another model (`AppleToolDispatcher`), no more of
        /// Apple's reply is shown.
        @available(iOS 26, *)
        static func relay(
            _ stream: some AsyncSequence<some Any, any Error>,
            to continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
            gate: AppleReplyGate?
        ) async throws -> String {
            var reply = AppleReplyRelay { delta in
                guard gate?.admitText() ?? true else { return }
                continuation.yield(.textDelta(delta))
            }
            do {
                for try await snapshot in stream {
                    try Task.checkCancellation()
                    try reply.receive(Self.extractText(from: snapshot))
                }
                reply.finish()
                return reply.generated
            } catch {
                if reply.shown.isEmpty || error is CancellationError { throw error }
                throw FailedAfterOutput(underlying: error)
            }
        }

        /// A stream failure after part of the reply reached the user.
        private struct FailedAfterOutput: Error {
            let underlying: Error
        }

        /// Pulls the cumulative text out of a Foundation Models stream snapshot.
        /// Snapshot types vary across SDK revisions; reflect on `.content` so we
        /// don't have to bind to a specific concrete type. A snapshot that is
        /// neither throws rather than returning its debug description, which
        /// would otherwise stream to the user as the reply.
        @available(iOS 26, *)
        private static func extractText(from snapshot: Any) throws -> String {
            let mirror = Mirror(reflecting: snapshot)
            if let content = mirror.children.first(where: { $0.label == "content" })?.value as? String {
                return content
            }
            // Some SDK builds expose a plain String snapshot; others a wrapper.
            if let str = snapshot as? String {
                return str
            }
            throw UnreadableSnapshot(typeName: String(describing: type(of: snapshot)))
        }

        /// A stream snapshot whose text could not be found. Reaches the chat
        /// through `translate` as the generic "couldn't answer" failure, with
        /// the type logged.
        private struct UnreadableSnapshot: Error {
            let typeName: String
        }

        private static func buildPrompt(from messages: [ChatTurn]) -> String {
            // Render the conversation history as a transcript. The model continues
            // from the trailing "Assistant:" position when it sees a final "User:" turn.
            var lines: [String] = []
            for turn in messages {
                switch turn.role {
                case .user: lines.append("User: \(turn.text)")
                case .assistant: lines.append("Assistant: \(turn.text)")
                }
            }
            // Trailing newline cues the model to write the next assistant turn.
            return lines.joined(separator: "\n\n") + "\n\nAssistant:"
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

        /// Maps a Foundation Models failure to the shared error enum by
        /// its `AppleModelFailure`. A refusal or guardrail block becomes
        /// `.guardrailViolation`, which is shown as it is and never sent on
        /// to another provider; a failure with no reason of its own
        /// is logged and reported as a generic failure, which the chat may
        /// hand to another provider.
        ///
        /// A `web_search` call that escalated the turn
        /// (`AppleWebSearchEscalation`) becomes `.needsWebSearch`
        /// (`webSearchEscalation(in:)`).
        @available(iOS 26, *)
        static func translate(_ error: Error) -> Error {
            if let partial = error as? FailedAfterOutput { return translate(partial.underlying) }
            if let shared = error as? AIProviderError { return shared }
            if let escalation = webSearchEscalation(in: error) { return escalation }
            return message(for: AppleModelFailure(error), error: error)
        }

        /// `.needsWebSearch` when `error` is the escalation a `web_search`
        /// call threw. Foundation Models wraps an error a tool throws in a
        /// `LanguageModelSession.ToolCallError`, whose `underlyingError` is
        /// the tool's own; the bare error is accepted as well.
        @available(iOS 26, *)
        static func webSearchEscalation(in error: Error) -> AIProviderError? {
            let underlying = (error as? LanguageModelSession.ToolCallError)?.underlyingError ?? error
            guard underlying is AppleWebSearchEscalation else { return nil }
            debugLog("[AppleFoundation] turn escalated for a web search")
            return .needsWebSearch
        }

        @available(iOS 26, *)
        private static func message(for failure: AppleModelFailure, error: Error) -> AIProviderError {
            let bundle = LanguageManager.appBundle
            switch failure {
            case .refused:
                return AIProviderError.guardrailViolation
            case let .rateLimited(resetDate):
                let until = AppleModelPause.begin(resetDate: resetDate)
                debugLog("[AppleFoundation] rate limited by Apple (\(AppleModelFailure.rateLimitDetail(of: error))); no requests until \(Int(until.timeIntervalSinceNow)) s from now", level: .warning)
                return AIProviderError.applePaused(until: until)
            case .busy:
                return AIProviderError.rateLimited
            case .notReady:
                return AIProviderError.modelUnavailable(String(localized: "Apple Intelligence isn't ready on this device yet. Try again later, or add another model in Settings → Flo.", bundle: bundle))
            case .unsupportedLanguage:
                return AIProviderError.modelUnavailable(String(localized: "Apple Intelligence doesn't support this language yet. Add another model in Settings → Flo.", bundle: bundle))
            case .contextOverflow, .unexplained:
                debugLog("[AppleFoundation] generation failed: \(error)", level: .warning)
                return couldNotAnswer
            }
        }

        /// The framework's own text reached the chat as "The operation
        /// couldn't be completed. (FoundationModels.LanguageModelSession.
        /// GenerationError error -1.)", so a generic failure gets this instead.
        private static var couldNotAnswer: AIProviderError {
            .unknown(String(localized: "Apple Intelligence couldn't answer that. Try again, or ask it another way.", bundle: LanguageManager.appBundle))
        }
    #endif
}

// MARK: - Session continuity

/// A question and the Apple reply to it, as `AppleFoundationProvider`'s
/// session cache compares them: the question's turn id and the reply text,
/// trimmed. Equal only when the chat still holds exactly what the cached
/// session generated for exactly that question.
struct AppleExchange: Equatable, Sendable {
    let questionID: UUID
    let reply: String

    init(questionID: UUID, reply: String) {
        self.questionID = questionID
        self.reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The question and Apple reply just before the latest question in
    /// `messages`, or nil when the turn before it is not an Apple reply to a
    /// question.
    static func before(latestQuestionIn messages: [ChatTurn]) -> AppleExchange? {
        let history = messages.dropLast()
        guard let reply = history.last, reply.role == .assistant, reply.providerID == .apple,
              let question = history.dropLast().last, question.role == .user else { return nil }
        return AppleExchange(questionID: question.id, reply: reply.text)
    }
}

// MARK: - Reply length

/// How an Apple Intelligence reply stays inside its token cap
/// (`AppleContextCompactor.responseReserve`, 512 tokens) and ends cleanly
/// when it does not. Foundation Models reports no error when generation
/// stops at `maximumResponseTokens`; the reply simply ends, often
/// mid-sentence.
enum AppleReplyTrimmer {
    /// Appended to the Apple instructions. 150 words is well under the cap
    /// in every shipped language (about 350 English words fit in 512 tokens,
    /// and fewer in German, Japanese, Korean or Chinese).
    static let lengthRule = """
    # Length
    Keep every answer under 150 words: a few short sentences or a short list. \
    Always finish your last sentence. If there is more worth saying, offer to go on.
    """

    private static let terminators: Set<Character> = [".", "!", "?", "…", "。", "！", "？", "؟"]
    /// Terminators that end a sentence without a following space.
    private static let wideTerminators: Set<Character> = ["。", "！", "？"]
    /// Characters that may close a sentence after its terminator.
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "»", "」", "』", "*", "_"]

    /// True when the reply is long enough that it may have been stopped by
    /// the cap: three quarters of it by the compactor's estimate, which runs
    /// low for dense text such as numbers.
    static func mayHaveReachedCap(_ reply: String) -> Bool {
        AppleContextCompactor.estimateTokens(reply) * 4 >= AppleContextCompactor.responseReserve * 3
    }

    /// The text the user is finally shown: the reply as it is, unless it may
    /// have been stopped by the cap and ends mid-sentence, in which case it
    /// ends at its last complete sentence or line.
    static func finalText(_ reply: String) -> String {
        guard mayHaveReachedCap(reply), !endsSentence(reply) else { return reply }
        let complete = completePrefix(of: reply).trimmingCharacters(in: .whitespacesAndNewlines)
        return complete.isEmpty ? reply : complete
    }

    /// True when the reply's last visible character ends a sentence.
    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.reversed().first(where: { !closers.contains($0) }) else { return false }
        return terminators.contains(last)
    }

    /// The longest prefix of `text` that ends at a sentence or line end. A
    /// "." counts only once the next character is a space, so "3.5" is not
    /// split while it streams; "。", "！" and "？" count at once.
    static func completePrefix(of text: String) -> String {
        var end = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            index = text.index(after: index)
            if let boundary = sentenceEnd(after: char, at: index, in: text) { end = boundary }
        }
        return String(text[..<end])
    }

    /// Where a sentence or line ends when `char` sits just before `index`, or
    /// nil when it does not end one there.
    private static func sentenceEnd(after char: Character, at index: String.Index, in text: String) -> String.Index? {
        if char.isNewline { return index }
        guard terminators.contains(char) else { return nil }
        let closed = afterClosers(in: text, from: index)
        let followedBySpace = closed < text.endIndex && text[closed].isWhitespace
        return wideTerminators.contains(char) || followedBySpace ? closed : nil
    }

    private static func afterClosers(in text: String, from start: String.Index) -> String.Index {
        var index = start
        while index < text.endIndex, closers.contains(text[index]) {
            index = text.index(after: index)
        }
        return index
    }
}

/// Turns Apple's cumulative reply snapshots into text deltas, a complete
/// sentence or line at a time. The unfinished tail is held back until it
/// is finished or the reply ends; `finish()` then shows it, unless the
/// reply ran into the token cap mid-sentence (`AppleReplyTrimmer.finalText`).
struct AppleReplyRelay {
    /// The text yielded so far.
    private(set) var shown = ""
    private var latest = ""
    private let emit: (String) -> Void

    init(emit: @escaping (String) -> Void) {
        self.emit = emit
    }

    mutating func receive(_ snapshot: String) {
        latest = snapshot
        show(AppleReplyTrimmer.completePrefix(of: snapshot))
    }

    /// Everything the model generated, including a tail `finish()` dropped.
    var generated: String {
        latest
    }

    /// Shows the rest of the reply.
    mutating func finish() {
        show(AppleReplyTrimmer.finalText(latest))
    }

    /// Yields what `text` adds past the length already shown. Snapshots
    /// normally extend the shown text, and then that is exactly the new part.
    /// The chat appends deltas and cannot retract one, so a snapshot that
    /// rewrote text already shown cannot be shown as written: only what lies
    /// past the shown length is added, and nothing is repeated.
    private mutating func show(_ text: String) {
        guard text.count > shown.count else { return }
        let delta = String(text.dropFirst(shown.count))
        emit(delta)
        shown += delta
    }
}
