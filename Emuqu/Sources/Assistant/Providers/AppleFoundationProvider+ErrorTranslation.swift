// Mapping a Foundation Models failure to the shared provider error and the
// message the chat shows.

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

extension AppleFoundationProvider {
    #if canImport(FoundationModels)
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
