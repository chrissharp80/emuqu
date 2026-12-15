#if canImport(FoundationModels)
    @testable import Emuqu
    import FoundationModels
    import XCTest

    /// A refusal has to be recognised whichever error type the system throws:
    /// one that is not recognised may be handed to another provider.
    final class AppleModelFailureTests: XCTestCase {
        @available(iOS 26, *)
        func testGenerationErrorsAreRead() throws {
            typealias Failure = LanguageModelSession.GenerationError
            let context = Failure.Context(debugDescription: "test")
            XCTAssertEqual(AppleModelFailure(Failure.guardrailViolation(context)), .refused)
            XCTAssertEqual(AppleModelFailure(Failure.refusal(.init(transcriptEntries: []), context)), .refused)
            XCTAssertEqual(AppleModelFailure(Failure.exceededContextWindowSize(context)), .contextOverflow)
            XCTAssertEqual(AppleModelFailure(Failure.rateLimited(context)), .rateLimited(resetDate: nil))
            XCTAssertEqual(AppleModelFailure(CancellationError()), .unexplained)
        }

        @available(iOS 27, *)
        func testLanguageModelErrorsAreRead() throws {
            XCTAssertEqual(AppleModelFailure(LanguageModelError.guardrailViolation(.init(debugDescription: "test"))), .refused)
            XCTAssertEqual(AppleModelFailure(LanguageModelError.refusal(.init(explanation: "test", debugDescription: "test"))), .refused)
            let overflow = LanguageModelError.ContextSizeExceeded(contextSize: 4096, tokenCount: 5000, debugDescription: "test")
            XCTAssertEqual(AppleModelFailure(LanguageModelError.contextSizeExceeded(overflow)), .contextOverflow)
            XCTAssertEqual(AppleModelFailure(LanguageModelSession.Error.concurrentRequests), .busy)
            let reset = Date(timeIntervalSince1970: 1_000)
            let limited = LanguageModelError.rateLimited(.init(resetDate: reset, debugDescription: "test"))
            XCTAssertEqual(AppleModelFailure(limited), .rateLimited(resetDate: reset))
        }

        /// Apple's rate limit pauses the app until Apple's reset time, and
        /// the chat is told until when; a request still running elsewhere on
        /// the model is only busy and pauses nothing.
        @available(iOS 27, *)
        func testARateLimitPausesTheAppleModelUntilItsResetTime() throws {
            AppleModelPause.clear()
            defer { AppleModelPause.clear() }
            let reset = Date().addingTimeInterval(300)
            let limited = LanguageModelError.rateLimited(.init(resetDate: reset, debugDescription: "test"))
            guard case let .applePaused(until) = AppleFoundationProvider.translate(limited) as? AIProviderError else {
                return XCTFail("a rate limit did not pause the model")
            }
            XCTAssertEqual(until, reset)
            XCTAssertEqual(AppleModelPause.pausedUntil(), reset)
            AppleModelPause.clear()
            guard case .rateLimited = AppleFoundationProvider.translate(LanguageModelSession.Error.concurrentRequests) as? AIProviderError else {
                return XCTFail("a busy model was not reported as busy")
            }
            XCTAssertNil(AppleModelPause.pausedUntil())
        }

        /// The app's own error, thrown before any request (the pause), reaches
        /// the chat as it is.
        @available(iOS 26, *)
        func testTheAppsOwnErrorPassesThroughUnchanged() throws {
            let until = Date().addingTimeInterval(60)
            guard case let .applePaused(passed) = AppleFoundationProvider.translate(AIProviderError.applePaused(until: until)) as? AIProviderError else {
                return XCTFail("the pause was rewritten")
            }
            XCTAssertEqual(passed, until)
        }

        @available(iOS 27, *)
        func testARefusalOfEitherKindReachesTheChatAsAGuardrail() throws {
            let refusals: [Error] = [
                LanguageModelSession.GenerationError.guardrailViolation(.init(debugDescription: "test")),
                LanguageModelError.guardrailViolation(.init(debugDescription: "test"))
            ]
            for refusal in refusals {
                XCTAssertEqual((AppleFoundationProvider.translate(refusal) as? AIProviderError)?.isAppleGuardrail, true)
            }
        }
    }
#endif
