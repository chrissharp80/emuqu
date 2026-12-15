#if canImport(FoundationModels)
    import Foundation
    import FoundationModels

    /// Why Apple's on-device model ended a turn without an answer.
    ///
    /// Foundation Models reports a failure with one set of types on iOS 26
    /// (`LanguageModelSession.GenerationError`) and another from iOS 27
    /// (`LanguageModelError` and two smaller enums). Both are read here, so a
    /// refusal is a refusal on either: it is shown as it is and never sent on
    /// to another provider.
    @available(iOS 26, *)
    enum AppleModelFailure: Equatable {
        case contextOverflow
        case refused
        /// Apple rate limited the app; `resetDate` is when it expects to
        /// take requests again, when it says.
        case rateLimited(resetDate: Date?)
        /// Another request was already running on the model.
        case busy
        case notReady
        case unsupportedLanguage
        case unexplained

        init(_ error: Error) {
            if let generationError = error as? LanguageModelSession.GenerationError {
                self.init(generationError: generationError)
            } else if #available(iOS 27, *) {
                self.init(currentError: error)
            } else {
                self = .unexplained
            }
        }

        private init(generationError: LanguageModelSession.GenerationError) {
            switch generationError {
            case .exceededContextWindowSize: self = .contextOverflow
            case .guardrailViolation, .refusal: self = .refused
            case .rateLimited: self = .rateLimited(resetDate: nil)
            case .concurrentRequests: self = .busy
            case .assetsUnavailable: self = .notReady
            case .unsupportedLanguageOrLocale: self = .unsupportedLanguage
            default: self = .unexplained
            }
        }

        @available(iOS 27, *)
        private init(currentError: Error) {
            switch currentError {
            case LanguageModelError.contextSizeExceeded: self = .contextOverflow
            case LanguageModelError.guardrailViolation, LanguageModelError.refusal: self = .refused
            case let LanguageModelError.rateLimited(info): self = .rateLimited(resetDate: info.resetDate)
            case LanguageModelSession.Error.concurrentRequests: self = .busy
            case SystemLanguageModel.Error.assetsUnavailable: self = .notReady
            case LanguageModelError.unsupportedLanguageOrLocale: self = .unsupportedLanguage
            default: self = .unexplained
            }
        }

        /// What Apple said about a rate limit, for the log: its reset time,
        /// its description and its metadata keys. Empty for any other error.
        static func rateLimitDetail(of error: Error) -> String {
            if #available(iOS 27, *), case let LanguageModelError.rateLimited(info) = error {
                let reset = info.resetDate.map { "\(Int($0.timeIntervalSinceNow)) s" } ?? "none"
                return "reset in \(reset), \(info.debugDescription), metadata keys \(info.metadata.keys.sorted())"
            }
            if let generationError = error as? LanguageModelSession.GenerationError, case .rateLimited = generationError {
                return "reset none, \(generationError)"
            }
            return ""
        }
    }
#endif
