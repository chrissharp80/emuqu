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
///
/// This file holds the catalog, the conformance and the entry of a send. A
/// record or Help Center answer is in `+RecordReplies`, the attempts in
/// `+Attempts`, what each sends in `+TurnPlan`, the session cache in
/// `+SessionCache`, streaming the reply in `+ReplyStream`, error mapping in
/// `+ErrorTranslation`, and Apple's request budget in `+Budget`.
final class AppleFoundationProvider: AIProvider {
    // MARK: - Static catalog

    static let model = ModelOption(
        providerID: .apple,
        apiID: "apple.foundation.on-device",
        displayName: "Apple Intelligence",
        blurb: "On-device · free · private",
        contextWindow: AppleContextCompactor.deviceWindow,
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
}
