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

    /// Settings of the test's own, on fresh-install defaults (the AI
    /// Assistant on), in a container in force for the test: a request's gate
    /// and the view model read the AI Assistant switch from it, never from the
    /// host, whose settings listeners act on every write. Installed before
    /// any view model is built, as `ChatServices(.current)` keeps the
    /// container it is given.
    private var settingsManager: SettingsManager { AppDependencies.current.app.settingsManager }

    override func setUp() async throws {
        try await super.setUp()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProviderConsentTrackerTests-\(UUID().uuidString)", isDirectory: true)
        let settings = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        let dependencies = AppDependencies()
        dependencies.overrides.settingsManager = settings
        let scope = AppDependencies.install(dependencies)
        addTeardownBlock { @MainActor in
            scope.end()
            _ = settings.flushPendingWritesSynchronously()
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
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
        settingsManager.settings.enableAIAssistant = false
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

    /// Versions 1 to 10 were one number shared by every provider, so each
    /// provider's consent may be stored under any of them. Every provider's
    /// current version is at least 10, the last shared one, so it never goes
    /// back below a sheet that first named a disclosure: version 2 the
    /// DeepSeek, Tavily and location notes, 3 the vitals, profile and memory,
    /// 4 the contacts and Anthropic's own search, 5 the steps, trail, home
    /// address and notes, 6 MET Norway, 7 both Overpass hosts, 8 the vendors'
    /// model training, 9 the scores and live workout figures.
    func testEveryProvidersVersionIsAtLeastTheLastSharedOne() {
        for provider in ProviderConsentTracker.providersRequiringConsent {
            XCTAssertGreaterThanOrEqual(ProviderConsentTracker.disclosures[provider] ?? 0, 10, provider.rawValue)
        }
    }

    /// Version 9's sheet told DeepSeek and Gemini users they would see Apple
    /// Health data, which they are no longer sent, and did not say so.
    func testAppleHealthWithheldFromTrainingProvidersAsksThemAgain() {
        let language = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        defer { LanguageManager.shared.setLanguage(language) }
        for provider in [ProviderID.deepseek, .gemini] {
            XCTAssertGreaterThanOrEqual(ProviderConsentTracker.disclosures[provider] ?? 0, 10, provider.rawValue)
            let text = ProviderConsentSheet.disclosureText(for: provider).joined(separator: "\n")
            XCTAssertTrue(text.contains("No reading Emuqu takes from Apple Health"), provider.rawValue)
            XCTAssertFalse(text.contains("Your overnight vitals"), "\(provider.rawValue)'s sheet still lists Apple Health vitals")
        }
        XCTAssertTrue(ProviderConsentSheet.disclosureText(for: .anthropic).joined().contains("Your overnight vitals"))
    }

    /// Every sheet since version 14: the search query goes to Tavily when a
    /// Tavily key is saved, which keeps queries and may train on them, and
    /// otherwise, with Claude set up, alone to Anthropic, which runs the
    /// search, whichever assistant asked; and the screen for figures, ages
    /// and sexes reads English and the languages Emuqu is translated into.
    func testEverySheetSaysHowWebSearchQueriesAreHandled() {
        let language = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        defer { LanguageManager.shared.setLanguage(language) }
        for provider in ProviderConsentTracker.providersRequiringConsent {
            XCTAssertGreaterThanOrEqual(ProviderConsentTracker.disclosures[provider] ?? 0, 14, provider.rawValue)
            let text = ProviderConsentSheet.disclosureText(for: provider).joined(separator: "\n")
            XCTAssertTrue(text.contains("may use them to train AI models"), provider.rawValue)
            XCTAssertTrue(text.contains("the query goes to Anthropic with your Claude key instead, on its own"), provider.rawValue)
            XCTAssertTrue(text.contains("Anthropic runs the search"), provider.rawValue)
            XCTAssertTrue(text.contains("in words in English or another language Emuqu is translated into"), provider.rawValue)
        }
    }

    /// Version 12's sheets for DeepSeek and Gemini say what they are given
    /// as it is shaped for them: no live pace or distance the pedometer
    /// measured, the scores and load that can count Apple Health's sleep and
    /// workouts, and no memory saved before this version. The other
    /// providers' sheets keep their own wording.
    func testTrainingProvidersSheetsMatchWhatTheyAreGiven() {
        let language = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        defer { LanguageManager.shared.setLanguage(language) }
        for provider in [ProviderID.deepseek, .gemini] {
            XCTAssertGreaterThanOrEqual(ProviderConsentTracker.disclosures[provider] ?? 0, 12, provider.rawValue)
            let text = ProviderConsentSheet.disclosureText(for: provider).joined(separator: "\n")
            XCTAssertFalse(text.contains("Your live pace, distance, power, cadence"), "\(provider.rawValue)'s sheet says it sees the pedometer's pace and cadence")
            XCTAssertTrue(text.contains("Your live pace and distance from GPS, a foot pod or an indoor trainer"), provider.rawValue)
            XCTAssertTrue(text.contains("can count your Apple Health sleep and workouts"), provider.rawValue)
            XCTAssertTrue(text.contains("before this version of Emuqu are not sent"), provider.rawValue)
            XCTAssertFalse(text.contains("+ workouts recorded in Emuqu"), "\(provider.rawValue)'s sheet says its load counts only workouts recorded in Emuqu")
        }
        for provider in [ProviderID.anthropic, .openai, .grok] {
            let text = ProviderConsentSheet.disclosureText(for: provider).joined(separator: "\n")
            XCTAssertTrue(text.contains("Your live pace, distance, power, cadence"), provider.rawValue)
            XCTAssertFalse(text.contains("before this version of Emuqu are not sent"), provider.rawValue)
        }
    }

    /// Version 13's sheets for DeepSeek and Gemini say they get the elevation
    /// figures worked out from the barometer, which measure the terrain, but
    /// not its raw readings, and that the METs worked out from the
    /// pedometer's pace are withheld with it; neither promises that nothing
    /// from the barometer is sent.
    func testTrainingProvidersSheetsSayWhatTheBarometerAndPedometerGive() {
        let language = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        defer { LanguageManager.shared.setLanguage(language) }
        for provider in [ProviderID.deepseek, .gemini] {
            XCTAssertGreaterThanOrEqual(ProviderConsentTracker.disclosures[provider] ?? 0, 13, provider.rawValue)
            let text = ProviderConsentSheet.disclosureText(for: provider).joined(separator: "\n")
            XCTAssertTrue(text.contains("Your elevation gain and loss, grade and climbs"), provider.rawValue)
            XCTAssertTrue(text.contains("second-by-second readings are not sent"), provider.rawValue)
            XCTAssertTrue(text.contains("cadence and METs the pedometer measured"), provider.rawValue)
            XCTAssertFalse(text.contains("motion sensor"), "\(provider.rawValue)'s sheet promises nothing from the motion sensor is sent")
        }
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
    /// tell which the user has, so Gemini states both, and that it is never
    /// sent Apple Health data because of it.
    func testGeminiStatesBothFreeAndPaidTerms() {
        XCTAssertEqual(ProviderConsentSheet.dataUseNotes(for: .gemini).count, 3)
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
                systemPrompt: "", tools: [], factRegistries: .serving(registry), turnID: reply.id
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

// MARK: - Each consent sheet's text and its provider's version

extension ProviderConsentTrackerTests {
    /// The SHA-256 of what each provider's consent sheet discloses, in
    /// English, recorded for each version of that provider's sheet
    /// (`disclosureDigest(for:)`). Versions 9 and 10 were read from the sheet
    /// as it stood at each. No provider showed version 12 but DeepSeek and
    /// Gemini.
    private static let disclosureDigests: [ProviderID: [Int: String]] = [
        .anthropic: [
            9: "f80c602218f4f4c7eb7ed29ebafff08581e30d2a97168d31dce3750ca24c8a73",
            10: "f80c602218f4f4c7eb7ed29ebafff08581e30d2a97168d31dce3750ca24c8a73",
            11: "c4eb7a88f5c98fa5227ace61f9bbdc6c6500689561aed0a99741e5cf731c6e75",
            13: "fe75eb11377618aaa0c360fc7e7ff4e5b7c324e15e05c2620d562b20cf15fe36",
            14: "216156c89760ff65f6baae0e8cc11448af77e1d21208478cdcaa30f0f6839b80"
        ],
        .openai: [
            9: "cb7a88a3142ed9e0a393027c625140a317228fb1f1c0751fefc05e9638547399",
            10: "cb7a88a3142ed9e0a393027c625140a317228fb1f1c0751fefc05e9638547399",
            11: "adf85ebfabd85647c38177e00d2f74a28bc3424c83494bf4bb2fa8ab4c6c89ca",
            13: "a5a7bfd093ee8235c4f55a2c361cff24927a72357268b96882870327319a6a79",
            14: "b69b7c8be452facb2b4fbcf2c65f2b73c0afe646291d508e48c6df6ba9f0344a"
        ],
        .grok: [
            9: "d49149117e85a87ca733284085f884b9294ebfd35999ec8b49d5b45d0dabbdd6",
            10: "d49149117e85a87ca733284085f884b9294ebfd35999ec8b49d5b45d0dabbdd6",
            11: "2f5173a29c12da850767e246e37df18d0c2baaf81d300b0cce6e1bc63d977232",
            13: "a2c9b2b70ba2dc6cc7ceca4be2f2f2ead2477c0bb35d2a8be46726b26cffb44a",
            14: "ba92838c18aff75ef283e309ed86b88ca968a9021c94f7ae8b45dd94b3df6a58"
        ],
        .gemini: [
            9: "af46a70e1b212e7b2f319e7254b46dd78c9e80cfcaf1b496764f6ee2f7cf23d1",
            10: "334ef48ac3be21f6327b9e094cabf6b022aea1f5a38384e0ddecbb29e4cb6dd7",
            11: "27bda46dd8284fbf42173dcb75587e8460e36c00b72807740604264b6f2dc7c9",
            12: "1bd5e3f055ef52c6bb4c59a656328d9aa96f5e8d05ebf68bccc0fa9785f37feb",
            13: "a7ce862466a50ec51cd0c659e77be4e13ac54d6221bbdb41b6ed344fdc1b1440",
            14: "3f37a51f3df6009abcf0ffe19ea256cdfc84998ed29ae2bbaddef148e0dd7ddb"
        ],
        .deepseek: [
            9: "8b4826d1c3752162d7c622af80a423b092e023c643aaf4976106a99976da2154",
            10: "074541f0b60b8475165457307376a8c94746463ae8dba2cab8df8f1f8f0bdcbe",
            11: "3011d97d00654349e308b62a37b26bc09beb1bba7d8e4a46fd839d5eaa894e18",
            12: "8d99cae513b9cc9d121abf4aa29302d82fa7b21dae6d0165d5a21c53dfece3f1",
            13: "05d4a5bf06e3adb0470e1e52adae28114404e8275e25ec9f4589d3f1e00e6d41",
            14: "783d83239a9df57bd6d9f265e119c4fdf46be43e4331ba424f388a81054f2459"
        ]
    ]

    /// Consent given under one version covers that provider's sheet as it
    /// read then: any change to what a provider's sheet discloses has to come
    /// with a new version for that provider, so its users are asked again,
    /// and only theirs. A version names one text: the same number never
    /// records two digests, and no provider's version goes back.
    func testEachConsentSheetIsPinnedToItsProvidersVersion() {
        XCTAssertEqual(Set(Self.disclosureDigests.keys), ProviderConsentTracker.providersRequiringConsent,
                       "the digests must cover every provider that shows the consent sheet")
        for provider in ProviderConsentTracker.providersRequiringConsent.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let version = ProviderConsentTracker.disclosures[provider], let recorded = Self.disclosureDigests[provider] else {
                XCTFail("\(provider.rawValue) has no version or no recorded digests")
                continue
            }
            let digest = Self.disclosureDigest(for: provider)
            XCTAssertEqual(
                digest, recorded[version],
                "\(provider.rawValue)'s consent sheet changed: give it a new version, one above the highest any provider has, "
                    + "and record the new digest \(digest) under it in disclosureDigests."
            )
            XCTAssertEqual(version, recorded.keys.max(), "\(provider.rawValue)'s version went back below one already recorded")
        }
    }

    /// The "[rawValue]" line of `provider`, then every line its sheet
    /// discloses (`ProviderConsentSheet.disclosureText`), in English, joined
    /// with "\n"; the SHA-256 of that text's UTF-8, in lowercase hex.
    private static func disclosureDigest(for provider: ProviderID) -> String {
        let language = AppLanguage.current
        LanguageManager.shared.setLanguage(.en)
        defer { LanguageManager.shared.setLanguage(language) }
        let text = (["[\(provider.rawValue)]"] + ProviderConsentSheet.disclosureText(for: provider)).joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Consent kept under an earlier version

/// Consent stored under an earlier version of a provider's sheet does not
/// count for the sheet it shows now, read from a defaults suite of each
/// test's own.
@MainActor
final class ProviderConsentVersionTests: XCTestCase {
    private var defaults = UserDefaults.standard

    override func setUp() async throws {
        try await super.setUp()
        let name = "ProviderConsentVersionTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    }

    /// Consent given at `version`, as the app stored it then.
    private func storeConsent(_ provider: ProviderID, at version: Int) {
        defaults.set(true, forKey: "assistant.consent.v\(version).\(provider.rawValue)")
        defaults.set(Date(), forKey: "assistant.consent.v\(version).\(provider.rawValue).grantedAt")
    }

    /// Every sheet changed at 11, so consent given at 9 or 10 asks again.
    func testConsentUnderAnEarlierVersionAsksAgain() {
        for provider in ProviderConsentTracker.providersRequiringConsent {
            storeConsent(provider, at: 9)
            storeConsent(provider, at: 10)
        }
        let tracker = ProviderConsentTracker(defaults: defaults)
        for provider in ProviderConsentTracker.providersRequiringConsent {
            XCTAssertTrue(tracker.requiresConsent(provider), "\(provider.rawValue) was not asked again for a changed sheet")
            XCTAssertNil(tracker.consentGrantedAt(provider), provider.rawValue)
        }
    }

    /// Every sheet's web-search line changed at 13 and again at 14, so
    /// consent given at 11, 12 or 13 asks every provider's users again, and
    /// consent given at 14 does not.
    func testConsentUnderAnEarlierWebSearchLineAsksAgain() {
        for provider in ProviderConsentTracker.providersRequiringConsent {
            storeConsent(provider, at: 11)
            storeConsent(provider, at: 12)
            storeConsent(provider, at: 13)
        }
        let tracker = ProviderConsentTracker(defaults: defaults)
        for provider in ProviderConsentTracker.providersRequiringConsent {
            XCTAssertTrue(tracker.requiresConsent(provider), "\(provider.rawValue) was not asked again for a changed sheet")
            XCTAssertNil(tracker.consentGrantedAt(provider), provider.rawValue)
        }
        for provider in ProviderConsentTracker.providersRequiringConsent {
            storeConsent(provider, at: 14)
        }
        let current = ProviderConsentTracker(defaults: defaults)
        for provider in ProviderConsentTracker.providersRequiringConsent {
            XCTAssertFalse(current.requiresConsent(provider), "\(provider.rawValue) was asked again for an unchanged sheet")
        }
    }

    /// Accepting a provider's sheet stores consent under its current
    /// version, which a later tracker reads back with its date; withdrawing
    /// it survives a relaunch.
    func testConsentIsKeptUnderTheCurrentVersion() throws {
        let tracker = ProviderConsentTracker(defaults: defaults)
        tracker.acknowledge(.gemini)
        let version = try XCTUnwrap(ProviderConsentTracker.disclosures[.gemini])
        XCTAssertTrue(defaults.bool(forKey: "assistant.consent.v\(version).gemini"))
        XCTAssertFalse(ProviderConsentTracker(defaults: defaults).requiresConsent(.gemini))
        XCTAssertNotNil(ProviderConsentTracker(defaults: defaults).consentGrantedAt(.gemini))
        tracker.revoke(.gemini)
        XCTAssertTrue(ProviderConsentTracker(defaults: defaults).requiresConsent(.gemini))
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
