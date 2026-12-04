//
//  ProviderConsentTrackerTests.swift
//  EmuquTests
//
//  ProviderConsentTracker is the gate that prevents
//  PHI/PII reaching a third-party AI provider before the user explicitly
//  agrees. A regression here means HRV / sleep / location data flows to
//  OpenAI / Anthropic / etc. silently — directly violates the App Store
//  privacy posture and the wellness-app contract documented in SECURITY.md.
//
//  The tracker reads `UserDefaults.standard` directly, so these tests work on
//  the shared state: setUp records which providers the host app had consent
//  for and clears them, and tearDown puts that consent back.
//

import CryptoKit
@testable import Emuqu
import XCTest

@MainActor
final class ProviderConsentTrackerTests: XCTestCase {

    /// Note: ProviderConsentTracker uses `UserDefaults.standard` directly.
    /// We can't inject a custom suite
    /// without touching production code, so we work on the shared state.
    private let providersToReset: [ProviderID] = [.anthropic, .openai, .gemini, .grok, .deepseek]

    /// Providers the host app had consent for before this test ran. Restored
    /// in tearDown, so running the suite on a device or simulator does not
    /// withdraw consent the user gave and re-prompt them. The restored grant
    /// carries tearDown's date: the tracker has no way to set another one.
    private var hostConsent: [ProviderID] = []

    override func setUp() async throws {
        try await super.setUp()
        hostConsent = providersToReset.filter { !ProviderConsentTracker.shared.requiresConsent($0) }
        for p in providersToReset {
            ProviderConsentTracker.shared.revoke(p)
        }
    }

    override func tearDown() async throws {
        for p in providersToReset {
            ProviderConsentTracker.shared.revoke(p)
        }
        for p in hostConsent {
            ProviderConsentTracker.shared.acknowledge(p)
        }
        hostConsent = []
        try await super.tearDown()
    }

    /// Opens `request` as Anthropic's stream does, off the main actor.
    nonisolated private static func open(_ request: URLRequest) async throws {
        try await Task.detached {
            _ = try await ProviderHTTP.openStream(request, provider: .anthropic, services: AIProviderServices(.current)) { _, _ in .rateLimited }
        }.value
    }

    /// Consent is read as each request leaves, not once per turn: a summary,
    /// tool round or coach line sent after a withdrawal never connects.
    func testARequestWithoutConsentIsNotSent() async throws {
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://127.0.0.1:9/v1/messages")))
        do {
            try await Self.open(request)
            XCTFail("The request was sent without consent")
        } catch let AIProviderError.consentWithdrawn(provider) {
            XCTAssertEqual(provider, .anthropic)
        }
    }

    /// With consent the same request goes out (and fails to connect, as the
    /// address serves nothing): the check stops only what it should.
    func testARequestWithConsentIsSent() async throws {
        ProviderConsentTracker.shared.acknowledge(.anthropic)
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://127.0.0.1:9/v1/messages")))
        do {
            try await Self.open(request)
            XCTFail("Nothing listens on port 9, so the connection cannot succeed")
        } catch let error as URLError {
            // The connection was tried and refused: the request reached the
            // transport, past the consent check.
            XCTAssertNotEqual(error.code, .cancelled)
        } catch {
            XCTFail("The request stopped before the transport: \(error)")
        }
    }

    /// Switching the AI Assistant off stops a request even to a provider
    /// with consent: a summary, tool round or fallback after the switch
    /// never connects.
    func testARequestWithTheAssistantOffIsNotSent() async throws {
        ProviderConsentTracker.shared.acknowledge(.anthropic)
        let settingsManager = AppDependencies.current.app.settingsManager
        let wasOn = settingsManager.settings.enableAIAssistant
        settingsManager.settings.enableAIAssistant = false
        defer { settingsManager.settings.enableAIAssistant = wasOn }
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://127.0.0.1:9/v1/messages")))
        do {
            try await Self.open(request)
            XCTFail("The request was sent with the AI Assistant off")
        } catch let AIProviderError.consentWithdrawn(provider) {
            XCTAssertEqual(provider, .anthropic)
        }
    }

    /// The WhisperKit model, fetched from Hugging Face on first use, is
    /// loaded only for a voice session with voice mode on; Apple Speech
    /// never needs it.
    func testTheWhisperKitModelIsUsedOnlyWithVoiceModeOn() {
        let whisperKitApplies = STTProviderKind.effective(preferred: .whisperKit) == .whisperKit
        XCTAssertFalse(VoiceConversationController.usesWhisperKit(preferred: .whisperKit, voiceModeOn: false))
        XCTAssertFalse(VoiceConversationController.usesWhisperKit(preferred: .apple, voiceModeOn: true))
        XCTAssertFalse(VoiceConversationController.usesWhisperKit(preferred: .apple, voiceModeOn: false))
        XCTAssertEqual(VoiceConversationController.usesWhisperKit(preferred: .whisperKit, voiceModeOn: true), whisperKitApplies)
    }

    /// The tool gate refuses a provider without consent and lets Apple
    /// Intelligence, which needs none, through.
    func testTheToolGateRefusesAProviderWithoutConsent() throws {
        ProviderConsentTracker.shared.acknowledge(.openai)
        XCTAssertNoThrow(try AssistantToolRunner.requireConsentForTools(of: .openai, consent: .shared))
        ProviderConsentTracker.shared.revoke(.openai)
        XCTAssertThrowsError(try AssistantToolRunner.requireConsentForTools(of: .openai, consent: .shared)) { error in
            guard case .consentWithdrawn(.openai) = error as? AIProviderError else { return XCTFail("threw \(error)") }
        }
        XCTAssertNoThrow(try AssistantToolRunner.requireConsentForTools(of: .apple, consent: .shared))
    }

    func testAppleIntelligenceDoesNotRequireConsent() {
        // On-device — no data leaves the device, so consent isn't a gate.
        XCTAssertFalse(ProviderConsentTracker.shared.requiresConsent(.apple))
    }

    func testCloudProvidersRequireConsentByDefault() {
        for p in providersToReset {
            XCTAssertTrue(
                ProviderConsentTracker.shared.requiresConsent(p),
                "Cloud provider \(p.rawValue) must require consent before first send"
            )
        }
    }

    func testAcknowledgeFlipsRequiresConsent() {
        let p: ProviderID = .anthropic
        XCTAssertTrue(ProviderConsentTracker.shared.requiresConsent(p))
        ProviderConsentTracker.shared.acknowledge(p)
        XCTAssertFalse(ProviderConsentTracker.shared.requiresConsent(p))
    }

    func testAcknowledgePersistsAcrossInstances() {
        let p: ProviderID = .openai
        ProviderConsentTracker.shared.acknowledge(p)
        // Construct a second instance — values come back from UserDefaults.
        let newInstance = ProviderConsentTracker()
        XCTAssertFalse(newInstance.requiresConsent(p))
    }

    func testRevokeRequiresConsentAgain() {
        let p: ProviderID = .gemini
        ProviderConsentTracker.shared.acknowledge(p)
        XCTAssertFalse(ProviderConsentTracker.shared.requiresConsent(p))
        ProviderConsentTracker.shared.revoke(p)
        XCTAssertTrue(ProviderConsentTracker.shared.requiresConsent(p))
    }

    func testAcknowledgeAppleIsNoOp() {
        // Apple is not in providersRequiringConsent — acknowledge() must
        // not add it to acknowledgedProviders or persist anything.
        ProviderConsentTracker.shared.acknowledge(.apple)
        XCTAssertFalse(ProviderConsentTracker.shared.acknowledgedProviders.contains(.apple))
    }

    // MARK: - Consent record

    /// The schema version is what invalidates old consent when the disclosure
    /// changes. Each of these checks only a floor: the version is at least
    /// the one whose sheet first named a disclosure, so it never goes back
    /// below it. None of them notices a sheet edited without a bump;
    /// `testTheConsentSheetTextIsPinnedToTheSchemaVersion` does.
    ///
    /// At least 2: version 1's sheet did not name DeepSeek's data residency,
    /// Tavily web search or the location services.
    func testSchemaVersionIsAtLeastTwo() {
        XCTAssertGreaterThanOrEqual(
            ProviderConsentTracker.consentSchemaVersion, 2,
            "Version 1 predates the DeepSeek, Tavily and location disclosures. "
                + "Bump the schema in the same change that edits ProviderConsentSheet."
        )
    }

    /// At least 3: version 2's sheet did not name overnight vitals, the
    /// profile, or saved memory facts.
    func testSchemaVersionCoversTheFullDataList() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 3)
    }

    /// At least 4: version 3's sheet did not name the saved email contacts
    /// the assistant reads, or Anthropic's own web search on Claude.
    func testSchemaVersionCoversContactsAndServerSearch() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 4)
    }

    /// At least 5: version 4's sheet did not name today's steps, the Get Me
    /// Back trail, the saved home address, recording notes and tags, or
    /// memory notes and to-dos.
    func testSchemaVersionCoversStepsTrailHomeAndNotes() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 5)
    }

    /// At least 6: version 5's sheet named Open-Meteo for weather and heat
    /// tracking, where weather goes to MET Norway.
    func testSchemaVersionCoversTheWeatherProviderChange() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 6)
    }

    /// At least 7: version 6's sheet named one Overpass operator, where road
    /// and trail lookups also go to a second instance run by another.
    func testSchemaVersionCoversBothOverpassInstances() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 7)
    }

    /// At least 8: version 7's sheet did not say Google's free Gemini tier
    /// uses what it receives to improve its products with human review, or
    /// that DeepSeek's policy lists model training.
    func testSchemaVersionCoversModelTrainingDisclosures() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 8)
    }

    /// At least 9: version 8's sheet did not name the recovery scores and
    /// analysis each turn carries, or the live workout figures interval
    /// calls send.
    func testSchemaVersionCoversScoresAndLiveWorkoutFigures() {
        XCTAssertGreaterThanOrEqual(ProviderConsentTracker.consentSchemaVersion, 9)
    }

    /// Every hosted provider's sheet says what its vendor may do with the data
    /// (training, retention, human review); Apple never shows the sheet.
    func testEveryCloudProviderStatesItsDataUse() {
        for provider in ProviderConsentTracker.providersRequiringConsent {
            let notes = ProviderConsentSheet.dataUseNotes(for: provider)
            XCTAssertFalse(notes.isEmpty, "\(provider.rawValue) has no data-use disclosure")
            XCTAssertFalse(notes.contains { $0.isEmpty })
        }
        XCTAssertTrue(ProviderConsentSheet.dataUseNotes(for: .apple).isEmpty)
    }

    /// Google's terms differ between free and billed keys and the app cannot
    /// tell which the user has, so Gemini states both.
    func testGeminiStatesBothFreeAndPaidTerms() {
        XCTAssertEqual(ProviderConsentSheet.dataUseNotes(for: .gemini).count, 2)
    }

    /// The sheet says the only places data goes are the ones it names, so it
    /// names every Overpass host the client can ask.
    func testConsentSheetNamesEveryOverpassHost() throws {
        let bullet = ProviderConsentSheet.locationServicesBullet
        XCTAssertFalse(OverpassClient.endpoints.isEmpty)
        for endpoint in OverpassClient.endpoints {
            let host = try XCTUnwrap(endpoint.host)
            XCTAssertTrue(bullet.contains(host), "the consent sheet does not name \(host)")
        }
    }

    /// Consent carries the date it was granted so Settings can show the user
    /// what they agreed to and when — a bare Bool cannot answer that.
    func testAcknowledgeRecordsGrantDate() {
        XCTAssertNil(ProviderConsentTracker.shared.consentGrantedAt(.openai))
        let before = Date()
        ProviderConsentTracker.shared.acknowledge(.openai)
        let granted = ProviderConsentTracker.shared.consentGrantedAt(.openai)
        XCTAssertNotNil(granted)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(granted), before.addingTimeInterval(-1))
    }

    /// Withdrawal must clear the record as well as the flag. A stale date left
    /// behind would let Settings report "Agreed 25 Aug" for a provider the
    /// user had just switched off.
    func testRevokeClearsGrantDate() throws {
        ProviderConsentTracker.shared.acknowledge(.gemini)
        XCTAssertNotNil(ProviderConsentTracker.shared.consentGrantedAt(.gemini))
        ProviderConsentTracker.shared.revoke(.gemini)
        XCTAssertNil(ProviderConsentTracker.shared.consentGrantedAt(.gemini))
        XCTAssertTrue(ProviderConsentTracker.shared.requiresConsent(.gemini))
    }

    /// Withdrawal survives a relaunch. Consent that came back on next launch
    /// would be worse than no withdrawal control at all, because the user
    /// would believe they had stopped it.
    func testRevokePersistsAcrossInstances() {
        ProviderConsentTracker.shared.acknowledge(.grok)
        XCTAssertFalse(ProviderConsentTracker().requiresConsent(.grok))
        ProviderConsentTracker.shared.revoke(.grok)
        XCTAssertTrue(ProviderConsentTracker().requiresConsent(.grok))
    }

    // MARK: - Withdrawal during a turn

    private func makeViewModel() -> AssistantViewModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProviderConsentTrackerTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
        return AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
    }

    /// Switches the OpenAI provider on for the test and back afterwards.
    private func enableOpenAI() {
        let flags = FeatureFlags.shared
        let wasOn = flags.value(for: .providerOpenAIEnabled)
        flags.set(true, for: .providerOpenAIEnabled)
        addTeardownBlock { flags.set(wasOn, for: .providerOpenAIEnabled) }
    }

    /// Waits up to five seconds for `condition`, checking every 10 ms.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(TestTiming.s(5))
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting", file: file, line: line) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Consent withdrawn while the first of two tool calls is waiting on the
    /// outside world: the second call never runs and no further request goes
    /// to the model. The loop is driven directly, with no stream task to
    /// cancel, so only the per-call check can stop it.
    func testWithdrawingConsentDuringAToolCallStopsTheRestOfTheBatch() async throws {
        enableOpenAI()
        ProviderConsentTracker.shared.acknowledge(.openai)
        let viewModel = makeViewModel()
        let question = ChatTurn(role: .user, text: "Where am I and what is the weather?")
        let reply = ChatTurn(role: .assistant, text: "", providerID: .openai)
        viewModel.turns = [question, reply]
        let (held, second, requests) = (HeldTool(), ToolRunCounter(), RequestCounter())
        let registry = FactResolverRegistry { Date() }
        registry.register(TwoLocationToolsNamespace(first: held, second: second))
        let provider = ScriptedRoundsProvider(id: .openai, rounds: [
            [.toolUse(id: "1", name: "location_current", inputJSON: "{}"), .toolUse(id: "2", name: "location_situation", inputJSON: "{}"), .done],
            [.textDelta("Done."), .done]
        ], requests: requests)

        let loop = Task {
            try await viewModel.tools.runToolUseLoop(
                provider: provider, model: AppleFoundationProvider.model, outbound: [question],
                systemPrompt: "", tools: [], factRegistry: registry, turnID: reply.id
            )
        }
        try await waitUntil { held.started }
        ProviderConsentTracker.shared.revoke(.openai)
        held.finish()

        do {
            _ = try await loop.value
            XCTFail("the turn went on after consent was withdrawn")
        } catch let AIProviderError.consentWithdrawn(provider) {
            XCTAssertEqual(provider, .openai)
        }
        XCTAssertEqual(second.runs, 0, "a tool ran after consent was withdrawn")
        XCTAssertEqual(requests.count, 1, "a request went to the model after consent was withdrawn")
    }

    /// A reply streaming from a provider whose consent is withdrawn stops at
    /// once: the task is cancelled, the text already shown stays, marked
    /// incomplete, and the banner says sharing is off.
    func testWithdrawingConsentStopsATurnStreamingFromThatProvider() async throws {
        ProviderConsentTracker.shared.acknowledge(.openai)
        let viewModel = makeViewModel()
        let reply = ChatTurn(role: .assistant, text: "Your recovery is", providerID: .openai)
        viewModel.turns = [ChatTurn(role: .user, text: "How did I recover?"), reply]
        let stream = startStandInStream(in: viewModel, turnID: reply.id, provider: .openai)

        ProviderConsentTracker.shared.revoke(.openai)
        try await waitUntil { !viewModel.isStreaming }

        XCTAssertTrue(stream.isCancelled, "the stream kept running after consent was withdrawn")
        XCTAssertEqual(viewModel.turns.last?.text, "Your recovery is", "the text already shown was lost")
        XCTAssertEqual(viewModel.turns.last?.incomplete, true)
        XCTAssertEqual(viewModel.errorMessage, AIProviderError.consentWithdrawn(.openai).errorDescription)
    }

    /// Withdrawing another provider's consent leaves the turn running.
    func testWithdrawingAnotherProvidersConsentLeavesTheTurnRunning() async throws {
        ProviderConsentTracker.shared.acknowledge(.openai)
        ProviderConsentTracker.shared.acknowledge(.anthropic)
        let viewModel = makeViewModel()
        let reply = ChatTurn(role: .assistant, text: "Your recovery is", providerID: .anthropic)
        viewModel.turns = [ChatTurn(role: .user, text: "How did I recover?"), reply]
        let stream = startStandInStream(in: viewModel, turnID: reply.id, provider: .anthropic)

        ProviderConsentTracker.shared.revoke(.openai)
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertTrue(viewModel.isStreaming)
        XCTAssertFalse(stream.isCancelled)
        XCTAssertNil(viewModel.errorMessage)
        viewModel.cancel()
    }

    /// Marks `viewModel` as streaming `turnID` from `provider`, with a task
    /// that waits until it is cancelled in place of a provider stream.
    private func startStandInStream(in viewModel: AssistantViewModel, turnID: UUID, provider: ProviderID) -> Task<Void, Never> {
        let stream = Task<Void, Never> {
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } catch {
                // swallow-ok: cancellation is how the stand-in stream ends.
            }
        }
        viewModel.streamTask = stream
        viewModel.isStreaming = true
        viewModel.streamingTurn = AssistantViewModel.StreamingTurn(turnID: turnID, provider: provider)
        return stream
    }

    func testRequiresConsentSetMatchesEnum() {
        // Defensive: every cloud provider in ProviderID should be in the
        // requiring-consent set. Forgetting to add a new provider here
        // is the exact regression this test catches.
        let cloudProviders = ProviderID.allCases.filter { $0 != .apple }
        for p in cloudProviders {
            XCTAssertTrue(
                ProviderConsentTracker.providersRequiringConsent.contains(p),
                "New cloud provider \(p.rawValue) is missing from providersRequiringConsent — would silently bypass the gate"
            )
        }
    }
}

// MARK: - The consent sheet's text and the schema version

extension ProviderConsentTrackerTests {
    /// The SHA-256 of everything the consent sheet discloses, in English,
    /// recorded for each consent schema version (`disclosureDigest`).
    private static let disclosureDigests: [Int: String] = [
        9: "c408856678e05cfa5623e9c019b23b3213ecc515761a3187dfd97074714b35b1"
    ]

    /// The providers whose sheets the digest covers, in the order it reads them.
    private static let disclosedProviders: [ProviderID] = [.anthropic, .openai, .gemini, .grok, .deepseek]

    /// Consent given under one schema version covers the sheet as it read
    /// then: any change to what the sheet discloses, for any provider, has
    /// to come with a new `consentSchemaVersion`, so everyone is asked again.
    func testTheConsentSheetTextIsPinnedToTheSchemaVersion() {
        XCTAssertEqual(Set(Self.disclosedProviders), ProviderConsentTracker.providersRequiringConsent,
                       "the digest must cover every provider that shows the consent sheet")
        let digest = Self.disclosureDigest()
        XCTAssertEqual(
            digest, Self.disclosureDigests[ProviderConsentTracker.consentSchemaVersion],
            "The consent sheet changed: bump ProviderConsentTracker.consentSchemaVersion and record the new digest \(digest) "
                + "under the new version in disclosureDigests."
        )
    }

    /// Each provider's "[rawValue]" line, then every line its sheet
    /// discloses (`ProviderConsentSheet.disclosureText`), in English, joined
    /// with "\n"; the SHA-256 of that text's UTF-8, in lowercase hex.
    private static func disclosureDigest() -> String {
        let language = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        defer { LanguageManager.shared.setLanguage(language) }
        let text = disclosedProviders
            .flatMap { ["[\($0.rawValue)]"] + ProviderConsentSheet.disclosureText(for: $0) }
            .joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Scripted tool-loop fixtures

/// A provider that plays one scripted round per request, picked by how many
/// tool rounds the request carries, and counts its requests.
struct ScriptedRoundsProvider: AIProvider {
    let id: ProviderID
    let rounds: [[AIStreamEvent]]
    let requests: RequestCounter
    var availableModels: [ModelOption] { [AppleFoundationProvider.model] }
    var requiresKey: Bool { false }
    var isAvailable: Bool { true }

    func send(
        messages _: [ChatTurn], model _: ModelOption, contextRendered _: String, systemPrompt _: String,
        tools _: [ToolSpec], toolRounds: [[ToolExchange]]
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let events = toolRounds.count < rounds.count ? rounds[toolRounds.count] : []
        let requests = requests
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                requests.count += 1
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }
}

/// How many requests a scripted provider received.
@MainActor
final class RequestCounter {
    var count = 0
}

/// How many times a test tool ran.
@MainActor
final class ToolRunCounter {
    private(set) var runs = 0

    func run() -> FactValue {
        runs += 1
        return .string("ran")
    }
}

/// A tool that waits, once it starts, until the test lets it finish.
@MainActor
final class HeldTool {
    private(set) var started = false
    private var release: CheckedContinuation<Void, Never>?

    func run() async -> FactValue {
        started = true
        await withCheckedContinuation { release = $0 }
        return .string("held")
    }

    func finish() {
        release?.resume()
        release = nil
    }
}

/// Two allowed action tools: `location_current` runs `first`,
/// `location_situation` runs `second`.
struct TwoLocationToolsNamespace: FactNamespaceResolver {
    let first: HeldTool
    let second: ToolRunCounter
    var namespace: String { "location" }

    var entries: [FactEntry] {
        let (first, second) = (first, second)
        return [
            .actionAsync(key: "location.current", description: "test", parameters: [], writes: .readOnly) { _ in await first.run() },
            .actionAsync(key: "location.situation", description: "test", parameters: [], writes: .readOnly) { _ in second.run() }
        ]
    }
}
