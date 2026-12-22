@testable import Emuqu
import XCTest

/// "I don't have that data" is allowed only after a lookup came back empty.
/// A refusal with no tool call this turn is taken off the screen and the
/// model is re-asked, once, to call the tools that answer; they run through
/// the loop like any other call.
@MainActor
final class BlindRefusalPolicyTests: XCTestCase {
    // MARK: - Recognising a refusal

    /// The replies from a real conversation, and what a reply that answers looks like.
    func testTheRefusalsUsersSawAreRecognised() {
        for text in [
            "I don't have that data right now — no lowest heart rate readings for the last week.",
            "I don\u{2019}t have that data right now — no overnight heart rate nadirs for every night this week.",
            "Sorry, I do not have that information.",
            "No tengo esos datos ahora mismo.",
            "I don't have access to your sleep history.", "I can't access the HRV readings from last week."
        ] {
            XCTAssertTrue(BlindRefusalPolicy.isRefusal(text), text)
        }
        XCTAssertFalse(BlindRefusalPolicy.isRefusal("Recovery 22/100 last night, down from 40 the night before."))
    }

    /// Saying the app does not hold something it does not hold is honest
    /// without a lookup.
    func testAnHonestRefusalOfWhatTheAppDoesNotHoldIsNotReasked() {
        for text in [
            "I don't have access to your Garmin Connect account.", "Exporting to Strava isn't available in the app.",
            "I don't have access to the internet in this chat."
        ] {
            XCTAssertFalse(BlindRefusalPolicy.isRefusal(text), text)
        }
    }

    func testOnlyABlindRefusalIsReasked() {
        let refusal = "I don't have that data right now."
        let afterLookup = BlindRefusalPolicy.reask(roundText: refusal, lookedUp: true)
        XCTAssertNil(afterLookup, "a refusal after a lookup stands")
        let answer = BlindRefusalPolicy.reask(roundText: "Your nadir was low.", lookedUp: false)
        XCTAssertNil(answer, "an answer is not re-asked")
        let blind = BlindRefusalPolicy.reask(roundText: refusal, lookedUp: false)
        XCTAssertEqual(blind?.role, .user)
    }

    // MARK: - The tool loop

    /// A refusal is held back from voice as it streams: the round may still
    /// withdraw it, so the speech cursor stops before it.
    func testAStreamedRefusalIsNotReleasedToVoice() {
        let viewModel = makeViewModel()
        let turn = ChatTurn(role: .assistant, text: "")
        viewModel.turns = [ChatTurn(role: .user, text: "What's my lowest heart rate of the last week?"), turn]
        let buffer = StreamTextBuffer(owner: viewModel, turnID: turn.id)
        let opening = "Let me see. "
        buffer.append(chunk: opening, thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        // Speech is released through the sentence's full stop; the space after it is not spoken.
        let released = opening.trimmingCharacters(in: .whitespaces).count
        XCTAssertEqual(viewModel.turns[1].text, opening, "the premise: the opening is published")
        XCTAssertEqual(viewModel.speakableTextCursor[turn.id], released, "a plain sentence is released")
        buffer.append(chunk: Self.refusal + " ", thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        buffer.append(chunk: "Sorry about that. ", thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        XCTAssertEqual(viewModel.speakableTextCursor[turn.id], released, "the refusal and what follows it wait for the round's checks")
    }

    /// A chat over the app's services, or over `consent` in place of the
    /// app's consent when one is given.
    private func makeViewModel(consent: ProviderConsentTracker? = nil) -> AssistantViewModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BlindRefusalPolicyTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
        let dependencies: AppDependencies
        if let consent {
            dependencies = AppDependencies()
            dependencies.overrides.providerConsentTracker = consent
        } else {
            dependencies = .current
        }
        return AssistantViewModel(
            services: ChatServices(dependencies),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
    }

    /// Turns OpenAI on for the test and returns consent to it, kept in a
    /// defaults suite of the test's own rather than the app's.
    private func enableOpenAI() throws -> ProviderConsentTracker {
        let flags = FeatureFlags.shared
        let wasOn = flags.value(for: .providerOpenAIEnabled)
        flags.set(true, for: .providerOpenAIEnabled)
        let suiteName = "BlindRefusalPolicyTests.\(UUID().uuidString)"
        let consent = ProviderConsentTracker(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        consent.acknowledge(.openai)
        addTeardownBlock {
            flags.set(wasOn, for: .providerOpenAIEnabled)
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        return consent
    }

    private static let refusal = "I don't have that data right now — no lowest heart rate readings for the last week."

    /// Runs the loop on `rounds`, one per request, and returns the reply and
    /// what each request was sent.
    private func run(_ rounds: [[AIStreamEvent]]) async throws -> (reply: String, sent: SentMessages) {
        let consent = try enableOpenAI()
        let viewModel = makeViewModel(consent: consent)
        let question = ChatTurn(role: .user, text: "What's my lowest heart rate of the last week?")
        let reply = ChatTurn(role: .assistant, text: "", providerID: .openai)
        viewModel.turns = [question, reply]
        let sent = SentMessages()
        let registry = FactResolverRegistry { Date() }
        registry.register(NightlyHeartRateNamespace())
        try await viewModel.tools.runToolUseLoop(
            provider: SequencedRoundsProvider(rounds: rounds, sent: sent), model: AppleFoundationProvider.model,
            outbound: [question], systemPrompt: "", tools: [], factRegistries: .serving(registry), turnID: reply.id
        )
        return (viewModel.turns.last?.text ?? "", sent)
    }

    func testABlindRefusalIsReplacedByTheAnswerAfterALookup() async throws {
        let (reply, sent) = try await run([
            [.textDelta(Self.refusal), .done],
            [.toolUse(id: "1", name: "lookup_fact", inputJSON: #"{"key":"nightly.heart_rate"}"#), .done],
            [.textDelta("Your lowest heart rate this week came on Tuesday night."), .done]
        ])
        XCTAssertEqual(reply, "Your lowest heart rate this week came on Tuesday night.", "the refusal must leave the screen")
        XCTAssertEqual(sent.requests.count, 3)
        let reask = sent.requests[1].last { $0.role == .user }?.text ?? ""
        XCTAssertTrue(reask.contains("Call the tools that answer the question now"), "the re-ask asks for the lookup: \(reask)")
        XCTAssertFalse(reask.contains("nightly.heart_rate"), "no tool ran outside the loop: \(reask)")
    }

    func testARefusalAfterALookupStands() async throws {
        let (reply, sent) = try await run([
            [.toolUse(id: "1", name: "lookup_fact", inputJSON: #"{"key":"nightly.heart_rate"}"#), .done],
            [.textDelta(Self.refusal), .done]
        ])
        XCTAssertEqual(reply, Self.refusal)
        XCTAssertEqual(sent.requests.count, 2)
    }

    func testATurnIsReaskedOnlyOnce() async throws {
        let (reply, sent) = try await run([[.textDelta(Self.refusal), .done], [.textDelta(Self.refusal), .done]])
        XCTAssertEqual(reply, Self.refusal)
        XCTAssertEqual(sent.requests.count, 2)
    }
}

// MARK: - Fixtures

/// What each request to a sequenced provider carried.
@MainActor
final class SentMessages {
    var requests: [[ChatTurn]] = []
}

/// A provider that plays its rounds in request order, one per request.
struct SequencedRoundsProvider: AIProvider {
    let rounds: [[AIStreamEvent]]
    let sent: SentMessages
    var id: ProviderID { .openai }
    var availableModels: [ModelOption] { [AppleFoundationProvider.model] }
    var requiresKey: Bool { false }
    var isAvailable: Bool { true }

    func send(
        messages: [ChatTurn], model _: ModelOption, contextRendered _: String, systemPrompt _: String,
        tools _: [ToolSpec], toolRounds _: [[ToolExchange]]
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let (rounds, sent) = (rounds, sent)
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                let index = sent.requests.count
                sent.requests.append(messages)
                for event in index < rounds.count ? rounds[index] : [.done] { continuation.yield(event) }
                continuation.finish()
            }
        }
    }
}

/// One fact the search can find for a nightly heart-rate question.
struct NightlyHeartRateNamespace: FactNamespaceResolver {
    var namespace: String { "nightly" }

    var entries: [FactEntry] {
        [.fixed(
            key: "nightly.heart_rate", description: "Lowest heart rate each night this week.", valueType: "List",
            availability: { .alwaysAvailable }, resolve: { .list([.record(["overnight_nadir_hr_bpm": .double(47)])]) }
        )]
    }
}
