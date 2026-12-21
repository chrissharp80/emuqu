//
//  AssistantProviderReplyTests.swift
//  EmuquTests
//
//  What reaches the user from a provider: the error shown when a key's
//  account has no credit (never a pointer to an outside purchase, App Store
//  3.1.1), the tools Apple Intelligence's small window keeps for a question,
//  how an Apple reply that reaches its token cap ends, the reasoning fields
//  each OpenAI-compatible request carries, and a Stop that ends a stream
//  reader as cancellation rather than a dropped connection.
//

@testable import Emuqu
import XCTest

// MARK: - Credit and billing replies

final class ProviderAccountReplyTests: XCTestCase {
    /// Each vendor's out-of-credit reply is recognised.
    func testEveryVendorsCreditFailureIsRecognised() {
        let bodies: [(Int, String)] = [
            (400, #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#),
            (429, #"{"error":{"message":"You exceeded your current quota.","type":"insufficient_quota","code":"insufficient_quota"}}"#),
            (402, #"{"error":{"message":"Insufficient Balance","type":"unknown_error"}}"#),
            (403, #"{"error":"Your newly created team doesn't have any credits yet."}"#)
        ]
        for (status, body) in bodies {
            XCTAssertTrue(ProviderAccountReply.isCreditExhausted(status: status, body: body), body)
        }
    }

    /// An ordinary rate limit or bad request is not a credit failure.
    func testOtherFailuresAreNotCreditFailures() {
        XCTAssertFalse(ProviderAccountReply.isCreditExhausted(status: 429, body: #"{"error":{"message":"Rate limit reached for requests"}}"#))
        XCTAssertFalse(ProviderAccountReply.isCreditExhausted(status: 400, body: #"{"error":{"message":"max_tokens is too large"}}"#))
    }

    /// The out-of-credit message names the vendor and points nowhere: no
    /// address, no billing page, no "add funds".
    func testOutOfCreditMessageHasNoPurchaseCallToAction() {
        for provider in ProviderID.allCases where provider != .apple {
            let message = AIProviderError.outOfCredit(provider).errorDescription ?? ""
            XCTAssertTrue(message.contains(provider.vendorName), message)
            XCTAssertFalse(message.contains(".com"), message)
            XCTAssertFalse(ProviderAccountReply.carriesPurchasePrompt(message), message)
        }
    }

    /// Vendor text that sends the user to pay is never shown verbatim.
    func testVendorPurchasePromptIsReplaced() {
        let vendorText = "Please enable billing on your project in Google AI Studio: https://aistudio.google.com/plan_information"
        for error in [AIProviderError.invalidResponse(vendorText), .modelUnavailable(vendorText), .unknown(vendorText)] {
            let shown = error.errorDescription ?? ""
            XCTAssertFalse(shown.contains("aistudio"), shown)
            XCTAssertFalse(shown.isEmpty)
        }
        XCTAssertEqual(AIProviderError.modelUnavailable("Model gpt-x not found").errorDescription, "Model gpt-x not found")
    }

    /// A credit failure may still be answered by another model where the
    /// routing mode allows it.
    func testOutOfCreditIsFallbackable() {
        XCTAssertTrue(AIProviderError.outOfCredit(.openai).isFallbackable)
    }
}

// MARK: - Apple tool ranking

final class AppleToolRankingTests: XCTestCase {
    /// Apple's window holds about a thousand tokens of tool descriptions.
    private let budget = 1024

    /// The cost Apple charges a tool, as `AppleFoundationProvider` counts it.
    private func appleCost(_ spec: ToolSpec) -> Int {
        AppleToolCatalog.estimatedTokens(for: spec)
    }

    /// The schema arrives in name order, and the window holds only its first
    /// few tools. A sleep question must lead with the sleep tool and keep it
    /// inside the budget, ahead of tools that merely sort first or whose
    /// examples share the question's wording ("how", "did").
    @MainActor
    func testSleepQuestionKeepsTheSleepToolWithinBudget() {
        let schema = CompactToolRouter.readTools().sorted { $0.name < $1.name }
        let ranked = ToolRetriever.ranked(for: "How did I sleep last night?", tools: schema)
        let kept = ToolRetriever.fitting(ranked, budget: budget, cost: appleCost)
        XCTAssertEqual(kept.tools.first?.name, "get_sleep")
        XCTAssertLessThanOrEqual(kept.tokens, budget)
        XCTAssertEqual(kept.tokens, kept.tools.map(appleCost).reduce(0, +))
        XCTAssertNotEqual(schema.first?.name, "get_sleep", "name order alone would not lead with it")
    }

    /// Ranking reorders and never drops: matches first, then the essentials,
    /// then the rest in the order given.
    @MainActor
    func testRankingKeepsEveryToolAndPutsEssentialsBeforeTheRest() {
        let schema = CompactToolRouter.readTools().sorted { $0.name < $1.name }
        let ranked = ToolRetriever.ranked(for: "ok thanks", tools: schema)
        XCTAssertEqual(Set(ranked.map(\.name)), Set(schema.map(\.name)))
        XCTAssertEqual(ranked.count, schema.count)
        XCTAssertEqual(ranked.first?.name, "find_data", "with no match, the essentials lead in schema order")
    }

    /// A tool too large for the room left is skipped, and smaller ones after
    /// it still fit.
    func testFittingSkipsWhatDoesNotFit() {
        let tools = ["a", "b", "c"].map {
            ToolSpec(name: $0, description: "", inputSchema: ToolSpec.InputSchema(properties: [:], required: []))
        }
        let cost: (ToolSpec) -> Int = { $0.name == "b" ? 80 : 30 }
        let kept = ToolRetriever.fitting(tools, budget: 70, cost: cost)
        XCTAssertEqual(kept.tools.map(\.name), ["a", "c"])
        XCTAssertEqual(kept.tokens, 60)
    }
}

// MARK: - Apple reply length

final class AppleReplyTrimmerTests: XCTestCase {
    /// Long enough that the cap may have stopped it.
    private let longBody = String(repeating: "Your recovery looks steady today. ", count: 60)

    func testCompletePrefixEndsAtTheLastSentenceOrLine() {
        XCTAssertEqual(AppleReplyTrimmer.completePrefix(of: "Good night. You slept we"), "Good night.")
        XCTAssertEqual(AppleReplyTrimmer.completePrefix(of: "- Sleep 6h 55m\n- HRV 4"), "- Sleep 6h 55m\n")
        XCTAssertEqual(AppleReplyTrimmer.completePrefix(of: "今日は良い。明日も"), "今日は良い。")
        XCTAssertEqual(AppleReplyTrimmer.completePrefix(of: "He said \"rest.\" Then"), "He said \"rest.\"")
    }

    /// A decimal point is not a sentence end while the number is streaming.
    func testDecimalIsNotASentenceEnd() {
        XCTAssertEqual(AppleReplyTrimmer.completePrefix(of: "Your TSB is 3.5 and"), "")
        XCTAssertEqual(AppleReplyTrimmer.completePrefix(of: "Your TSB is 3."), "")
    }

    func testShortReplyIsShownWhole() {
        XCTAssertEqual(AppleReplyTrimmer.finalText("Rest today"), "Rest today")
    }

    func testCappedReplyEndsAtItsLastCompleteSentence() {
        let cut = longBody + "Tomorrow you could try an eas"
        XCTAssertTrue(AppleReplyTrimmer.mayHaveReachedCap(cut))
        XCTAssertEqual(AppleReplyTrimmer.finalText(cut), longBody.trimmingCharacters(in: .whitespaces))
    }

    func testLongReplyThatEndsCleanlyIsKept() {
        let whole = longBody + "Rest well."
        XCTAssertEqual(AppleReplyTrimmer.finalText(whole), whole)
    }

    /// The relay shows complete sentences as they stream, holds the
    /// unfinished one, and shows it at the end of a reply that was not cut.
    func testRelayHoldsTheUnfinishedSentenceUntilTheEnd() {
        var emitted: [String] = []
        var relay = AppleReplyRelay { emitted.append($0) }
        relay.receive("Nice run. Your HR")
        XCTAssertEqual(emitted.joined(), "Nice run.")
        relay.receive("Nice run. Your HR stayed low")
        relay.finish()
        XCTAssertEqual(emitted.joined(), "Nice run. Your HR stayed low")
        XCTAssertEqual(relay.shown, "Nice run. Your HR stayed low")
    }

    func testRelayDropsTheTailOfACappedReply() {
        var emitted: [String] = []
        var relay = AppleReplyRelay { emitted.append($0) }
        let cut = longBody + "Tomorrow you could try an eas"
        relay.receive(cut)
        relay.finish()
        XCTAssertEqual(emitted.joined(), longBody.trimmingCharacters(in: .whitespaces))
        XCTAssertEqual(relay.generated, cut)
    }

    /// The instructions ask for less than the cap holds.
    func testLengthRuleAsksForShortAnswers() {
        XCTAssertTrue(AppleReplyTrimmer.lengthRule.contains("150 words"))
        XCTAssertLessThan(AppleContextCompactor.estimateTokens(AppleReplyTrimmer.lengthRule), 60)
    }
}

// MARK: - Apple session continuity

/// Apple's cached session is reused only while the chat still ends the way
/// the session remembers it (`AppleExchange`).
final class AppleExchangeTests: XCTestCase {
    private let question = ChatTurn(role: .user, text: "How did I sleep?")

    private func reply(_ text: String, from provider: ProviderID = .apple) -> ChatTurn {
        ChatTurn(role: .assistant, text: text, providerID: provider, modelID: "m")
    }

    func testTheExchangeBeforeTheNewQuestionIsReadFromTheChat() {
        let messages = [question, reply("Seven hours. "), ChatTurn(role: .user, text: "And my HRV?")]
        XCTAssertEqual(AppleExchange.before(latestQuestionIn: messages), AppleExchange(questionID: question.id, reply: "Seven hours."))
    }

    /// Regenerate removes the reply the session gave and asks the same
    /// question again: the exchange before it is the earlier one, so the
    /// session that holds the discarded answer is not reused.
    func testARegeneratedQuestionDoesNotMatchTheSessionsLastExchange() {
        let first = ChatTurn(role: .user, text: "Hi")
        let messages = [first, reply("Hello."), question]
        let sessionLastAnswered = AppleExchange(questionID: question.id, reply: "Seven hours.")
        XCTAssertNotEqual(AppleExchange.before(latestQuestionIn: messages), sessionLastAnswered)
    }

    /// A reply the output perimeter or the number check rewrote is not what
    /// the session generated.
    func testARewrittenReplyDoesNotMatch() {
        let messages = [question, reply("Seven and a half hours."), ChatTurn(role: .user, text: "And my HRV?")]
        XCTAssertNotEqual(
            AppleExchange.before(latestQuestionIn: messages),
            AppleExchange(questionID: question.id, reply: "Seven hours.")
        )
    }

    func testAReplyFromAnotherProviderIsNoAppleExchange() {
        let messages = [question, reply("Seven hours.", from: .anthropic), ChatTurn(role: .user, text: "And my HRV?")]
        XCTAssertNil(AppleExchange.before(latestQuestionIn: messages))
        XCTAssertNil(AppleExchange.before(latestQuestionIn: [question]))
    }
}

// MARK: - The request audit's streamed response

@MainActor
final class LLMRequestAuditResponseTests: XCTestCase {
    override func tearDown() async throws {
        LLMRequestAudit.shared.clear()
        try await super.tearDown()
    }

    /// A streamed reply keeps its full text up to the cap plus the slack,
    /// then is cut back to its last 60,000 characters, the kept count in
    /// step with the text.
    func testALongReplyIsCutBackToItsNewestText() {
        let audit = LLMRequestAudit.shared
        let id = audit.record(provider: "test", model: "m", systemPrompt: "", messagesJSON: "", toolsJSON: "")
        for _ in 0 ..< 6 { audit.append(textDelta: String(repeating: "a", count: 10_000), to: id) }
        XCTAssertEqual(audit.entries.first?.responseText.count, 60_000)
        audit.append(textDelta: String(repeating: "b", count: 10_001), to: id)
        let entry = audit.entries.first
        XCTAssertEqual(entry?.responseText.count, 60_000)
        XCTAssertEqual(entry?.responseCharacterCount, 60_000)
        XCTAssertEqual(entry?.responseText.suffix(10_001), Substring(String(repeating: "b", count: 10_001)))
    }
}

/// The prompt audit shows the request body as it went to the provider, not
/// the chat's own copy of the messages, which lacks the live state a cloud
/// provider splices in.
@MainActor
final class SentRequestAuditTests: XCTestCase {
    /// The round sets where the body goes for its task; the provider's
    /// stream runs in a task of its own, which must still find it.
    func testTheBodyReachesTheAuditFromTheProvidersStreamTask() async throws {
        let received = expectation(description: "the provider's task found the round's sink")
        let body = Data(#"{"messages":[{"role":"user","content":"<live_state>HRV 48</live_state> How did I sleep?"}]}"#.utf8)
        let sink: @Sendable (Data) -> Void = { sent in
            if sent == body { received.fulfill() }
        }
        let stream = ProviderRequestAudit.$sentBodySink.withValue(sink) {
            ProviderStream.make { _ in ProviderRequestAudit.sentBodySink?(body) }
        }
        for try await _ in stream {}

        await fulfillment(of: [received], timeout: TestTiming.s(2))
    }

    func testTheSentBodyIsKeptOnItsEntryReadably() throws {
        let audit = LLMRequestAudit.shared
        defer { audit.clear() }
        let id = audit.record(provider: "anthropic", model: "test", systemPrompt: "", messagesJSON: "[]", toolsJSON: "")

        audit.setSentBody(Data(#"{"b":1,"a":"<live_state>HRV 48</live_state>"}"#.utf8), for: id)

        let sent = try XCTUnwrap(audit.entries.first { $0.id == id }?.sentBody)
        XCTAssertTrue(sent.contains("<live_state>HRV 48</live_state>"), "the live state sent is shown")
        XCTAssertTrue(sent.contains("\n"), "pretty-printed for reading")
    }
}

/// A model named as its provider is ("Apple Intelligence") is shown once in
/// the Flo badge and the chat footer, not as "Apple Intelligence · Apple
/// Intelligence".
final class ProviderModelNameTests: XCTestCase {
    func testAModelNamedAsItsProviderIsNotRepeated() {
        XCTAssertNil(ProviderID.apple.distinctModelName(AppleFoundationProvider.model.displayName))
        XCTAssertNil(ProviderID.anthropic.distinctModelName(""))
        XCTAssertEqual(ProviderID.anthropic.distinctModelName("Sonnet 4.6"), "Sonnet 4.6")
        for provider in ProviderID.allCases {
            XCTAssertNil(provider.distinctModelName(provider.displayName), "\(provider)")
        }
    }
}

/// Stop cancels the reader's task. A reader whose lines then end cleanly
/// reports cancellation, not a dropped connection.
final class EndOfStreamCancellationTests: XCTestCase {
    /// Runs `read` in a task that is cancelled before it reads anything,
    /// and returns what it threw.
    private func errorFromCancelledReader(
        _ read: @escaping @Sendable (ProviderStream.Continuation) async throws -> Void
    ) async -> Error? {
        let (_, continuation) = AsyncThrowingStream<AIStreamEvent, Error>.makeStream()
        let reader = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await read(continuation)
        }
        do {
            try await reader.value
            return nil
        } catch {
            return error
        }
    }

    func testCancelledReaderEndsAsCancellation() async {
        let readers: [(String, @Sendable (ProviderStream.Continuation) async throws -> Void)] = [
            ("openai", { try await OpenAICompatibleStreamer.consumeSSE(SSEReplay.lines([]), providerID: .openai, continuation: $0) }),
            ("gemini", { try await GeminiProvider.consumeSSE(SSEReplay.lines([]), continuation: $0) }),
            ("anthropic", { try await AnthropicProvider.consumeSSE(SSEReplay.lines([]), continuation: $0) })
        ]
        for (name, read) in readers {
            let error = await errorFromCancelledReader(read)
            XCTAssertTrue(error is CancellationError, "\(name): \(String(describing: error))")
        }
    }
}

/// The reasoning fields each OpenAI-compatible provider sends. Flo's tool
/// rounds carry only calls and results, so a model whose API needs its
/// reasoning echoed between rounds must run with reasoning off.
final class OpenAICompatibleReasoningTests: XCTestCase {
    private func body(for reasoning: OpenAICompatibleStreamer.Reasoning) throws -> [String: Any] {
        let endpoint = try XCTUnwrap(URL(string: "https://example.invalid/chat/completions"))
        let call = OpenAICompatibleStreamer.StreamCall(
            providerID: .deepseek, endpoint: endpoint, reasoning: reasoning,
            messages: [ChatTurn(role: .user, text: "How did I sleep?")],
            model: DeepSeekProvider.models[0], contextRendered: "", systemPrompt: "rules",
            tools: [], toolRounds: []
        )
        let request = try OpenAICompatibleStreamer.requestFor(call, apiKey: "test-key")
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// DeepSeek thinks by default and then demands `reasoning_content` back
    /// on the next tool round (HTTP 400 otherwise), so it is sent thinking off.
    func testDeepSeekTurnsThinkingOff() throws {
        XCTAssertEqual(DeepSeekProvider.reasoning, .thinkingDisabled)
        let json = try body(for: DeepSeekProvider.reasoning)
        XCTAssertEqual((json["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertNil(json["reasoning_effort"])
    }

    /// gpt-6-luna takes tools on Chat Completions only at effort "none".
    func testOpenAISendsReasoningEffortNone() throws {
        XCTAssertEqual(OpenAIProvider.reasoning, .effortNone)
        let json = try body(for: OpenAIProvider.reasoning)
        XCTAssertEqual(json["reasoning_effort"] as? String, "none")
        XCTAssertNil(json["thinking"])
    }

    func testGrokSendsNoReasoningField() throws {
        XCTAssertEqual(GrokProvider.reasoning, .modelDefault)
        let json = try body(for: GrokProvider.reasoning)
        XCTAssertNil(json["thinking"])
        XCTAssertNil(json["reasoning_effort"])
    }
}
