#if canImport(FoundationModels)
    import Foundation
    import FoundationModels

    /// What Apple's request budget changes in a turn: no request while Apple
    /// has paused the app (`AppleModelPause`), and the reply in one request
    /// instead of a stream while Apple holds the app to its budget
    /// (`AppleBackgroundAllowance`).
    extension AppleFoundationProvider {
        /// Sends nothing while Apple's model has paused the app
        /// (`AppleModelPause`): a request then fails at once and, by
        /// developers' reports, keeps the lockout going.
        static func throwIfPaused() throws {
            guard let until = AppleModelPause.pausedUntil() else { return }
            debugLog("[AppleFoundation] not sent: Apple's model is paused for this app for \(Int(until.timeIntervalSinceNow)) s more")
            throw AIProviderError.applePaused(until: until)
        }

        /// A call made on the side of a turn (rewording a record answer, a
        /// Help Center answer), or nil when it fails. A rate limit it meets
        /// starts the pause (`translate`), so the turn's own request is not
        /// spent on a model that has just refused the app.
        @available(iOS 26, *)
        static func sparingCall<T>(_ operation: String, _ body: () async throws -> T) async -> T? {
            do {
                return try await body()
            } catch {
                if case .rateLimited = AppleModelFailure(error) { _ = translate(error) }
                debugLog("[\(operation)] failed: \(error.localizedDescription)", level: .warning)
                return nil
            }
        }

        /// Whether Apple holds the app to its request budget now
        /// (`AppleBackgroundAllowance.isBudgeted`), and the app's state for
        /// the log.
        @available(iOS 26, *)
        static func budget(for services: AIProviderServices) async -> (budgeted: Bool, appState: String) {
            await MainActor.run {
                let duringWorkout = services.liveWorkoutBroker.currentSnapshot() != nil
                return (AppleBackgroundAllowance.isBudgeted(duringWorkout: duringWorkout), AppleBackgroundAllowance.stateForLog)
            }
        }

        /// The reply to `prompt`, whole (`relayWhole`) or streamed (`relay`).
        @available(iOS 26, *)
        static func generate(
            _ session: LanguageModelSession,
            prompt: String,
            whole: Bool,
            to continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
            gate: AppleReplyGate?
        ) async throws -> String {
            if whole { return try await relayWhole(session, prompt: prompt, to: continuation, gate: gate) }
            return try await relay(session.streamResponse(to: prompt, options: replyOptions), to: continuation, gate: gate)
        }

        /// The whole reply in one request (`respond`), relayed as `relay`
        /// relays a stream. Used while Apple holds the app to its request
        /// budget (`AppleBackgroundAllowance.isBudgeted`): Apple's engineers
        /// advise it there, as streaming uses more power and reaches the
        /// limit sooner. Nothing is shown before the reply is complete, so a
        /// failure never cuts an answer partway.
        @available(iOS 26, *)
        static func relayWhole(
            _ session: LanguageModelSession,
            prompt: String,
            to continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
            gate: AppleReplyGate?
        ) async throws -> String {
            let text = try await session.respond(to: prompt, options: replyOptions).content
            try Task.checkCancellation()
            var reply = AppleReplyRelay { delta in
                guard gate?.admitText() ?? true else { return }
                continuation.yield(.textDelta(delta))
            }
            reply.receive(text)
            reply.finish()
            return reply.generated
        }
    }

    /// The fixed prefix of a turn sized to the device's window: the
    /// instructions cut to fit, and the token counts the plan budgets around.
    extension AppleFoundationProvider {
        /// The instructions cut to what the device's window leaves them, and
        /// the prefix's token counts, measured by the device model where it
        /// can count (`prefixCounter`).
        @available(iOS 26, *)
        static func measuredPrefix(
            composed: String, tools: (tools: [ToolSpec], tokens: Int), question: ChatTurn?, attempt: AppleContextCompactor.Attempt
        ) async -> (instructions: String, toolTokens: Int, fixedTokens: Int) {
            let counter = prefixCounter()
            let toolTokens = await counter.tokens(of: tools.tools, estimate: tools.tokens)
            let questionTokens = await counter.tokens(of: question?.text ?? "", part: "question")
            let room = AppleContextCompactor.instructionRoom(for: attempt, toolTokens: toolTokens, questionTokens: questionTokens)
            let instructions = withLengthRule(composed, cap: room)
            let fixedTokens = await counter.tokens(of: instructions, part: "instructions") + toolTokens
            return (instructions, toolTokens, fixedTokens)
        }

        /// The device model's own token count on iOS 26.4+
        /// (`SystemLanguageModel.tokenCount(for:)`), else the estimate. The
        /// tools are wrapped as the session gets them; their handlers are
        /// never called by a count.
        @available(iOS 26, *)
        static func prefixCounter() -> PrefixTokenCounter {
            guard #available(iOS 26.4, *) else { return .estimating }
            return PrefixTokenCounter(
                countText: { try await SystemLanguageModel.default.tokenCount(for: $0) },
                countTools: { try await modelToolTokens($0) }
            )
        }

        /// The device model's count for `specs` wrapped as session tools,
        /// with handlers a count never calls.
        @available(iOS 26.4, *)
        static func modelToolTokens(_ specs: [ToolSpec]) async throws -> Int {
            let tools = specs.compactMap { AppleToolCatalog.wrap($0, handler: uncalledToolHandler) }
            return try await SystemLanguageModel.default.tokenCount(for: tools)
        }

        /// The handler of a tool wrapped only to be counted.
        static let uncalledToolHandler: @Sendable (String) async throws -> String = { _ in "" }

        /// The composed instructions cut to `cap`, then the reply-length rule,
        /// which is kept whole whatever the cut.
        static func withLengthRule(_ composed: String, cap: Int) -> String {
            let rule = AppleReplyTrimmer.lengthRule
            let room = cap == Int.max ? cap : cap - AppleContextCompactor.estimateTokens(rule) - 1
            let cut = AppleContextCompactor.truncate(composed, toTokens: room, note: AppleContextCompactor.instructionsCutNote)
            return cut + "\n\n" + rule
        }
    }
#endif
