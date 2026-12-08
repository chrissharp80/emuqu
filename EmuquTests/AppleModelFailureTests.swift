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
            XCTAssertEqual(AppleModelFailure(Failure.rateLimited(context)), .busy)
            XCTAssertEqual(AppleModelFailure(CancellationError()), .unexplained)
        }

        @available(iOS 27, *)
        func testLanguageModelErrorsAreRead() throws {
            XCTAssertEqual(AppleModelFailure(LanguageModelError.guardrailViolation(.init(debugDescription: "test"))), .refused)
            XCTAssertEqual(AppleModelFailure(LanguageModelError.refusal(.init(explanation: "test", debugDescription: "test"))), .refused)
            let overflow = LanguageModelError.ContextSizeExceeded(contextSize: 4096, tokenCount: 5000, debugDescription: "test")
            XCTAssertEqual(AppleModelFailure(LanguageModelError.contextSizeExceeded(overflow)), .contextOverflow)
            XCTAssertEqual(AppleModelFailure(LanguageModelSession.Error.concurrentRequests), .busy)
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
