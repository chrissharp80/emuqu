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
#endif
