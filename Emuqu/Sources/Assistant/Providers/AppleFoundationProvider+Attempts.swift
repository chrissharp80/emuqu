// Running a turn: the full attempt, the trimmed retry after a context overflow,
// and one attempt's stream on its leased session.

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

extension AppleFoundationProvider {
    /// The attempt to retry with after `attempt` overflowed Apple's window,
    /// or nil when there is none. A turn that has already called a tool that
    /// changes the user's data (`AppleToolDispatcher.ranMutatingTool`) is
    /// not retried: the second attempt would make that call again.
    static func retryAfterOverflow(_ attempt: AppleContextCompactor.Attempt, ranMutatingTool: Bool) -> AppleContextCompactor.Attempt? {
        ranMutatingTool ? nil : attempt.afterOverflow
    }

    #if canImport(FoundationModels)
        /// Run the turn as `.full`; when that overflows Apple's window before
        /// any reply text reached the user, drop the session and run it once
        /// more as `.trimmed`. An overflow after text was shown is not retried:
        /// a second answer would be appended to the first. Nor is one after a
        /// tool changed the user's data (`retryAfterOverflow`).
        @available(iOS 26, *)
        static func runAttempts(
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

        /// True for Foundation Models' context-window overflow, the one
        /// failure a smaller second attempt can fix.
        @available(iOS 26, *)
        private static func isContextOverflow(_ error: Error) -> Bool {
            AppleModelFailure(error) == .contextOverflow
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
    #endif
}
