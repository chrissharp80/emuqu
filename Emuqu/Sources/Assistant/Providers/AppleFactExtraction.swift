import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

#if canImport(FoundationModels)
    /// Memory suggestions from Apple's on-device model by guided generation:
    /// its reply is generated against `ExtractedFacts`, so it is always a
    /// list of facts and there is no JSON format to ask for or text to parse.
    /// A cloud model is asked for JSON instead
    /// (`AssistantViewModel.cloudExtractionPrompt`).
    @available(iOS 26, *)
    enum AppleFactExtraction {
        @Generable
        struct ExtractedFacts {
            @Guide(
                description: "New lasting facts about the user, one short sentence each; empty when there are none",
                .maximumCount(UserFactsStore.maxSuggestions)
            )
            let facts: [String]
        }

        /// What Apple's model is told it does.
        static let instructions = "You extract lasting facts about the user from one exchange between the user and an assistant."

        /// The facts Apple's model finds in `prompt`; nil while Apple has
        /// paused the app (`AppleModelPause`), when the model fails, or when
        /// it runs past `timeout` (each logged).
        static func facts(in prompt: String, timeout: AssistantTimeout) async -> [String]? {
            if let until = AppleModelPause.pausedUntil() {
                debugLog("[AppleFactExtraction] not sent: Apple's model is paused for this app for \(Int(until.timeIntervalSinceNow)) s more")
                return nil
            }
            let facts = await FactResolveTimeout.withTimeout(timeout) { await respond(to: prompt) }
            if facts == nil { debugLog("[AppleFactExtraction] no facts: the model failed or ran past \(timeout.seconds) s", level: .warning) }
            return facts
        }

        /// One guided request on a session of its own, so it never touches
        /// the chat's cached session. A rate limit it meets starts the pause
        /// (`AppleFoundationProvider.sparingCall`).
        private static func respond(to prompt: String) async -> [String]? {
            await AppleFoundationProvider.sparingCall("AppleFactExtraction") {
                try await LanguageModelSession(instructions: instructions).respond(to: prompt, generating: ExtractedFacts.self).content.facts
            }
        }
    }
#endif
