@testable import Emuqu
import Foundation
import Speech
import XCTest

/// Voice's own teardown and interrupt silence the spoken reply without the
/// listening restart the chat's Stop gets (`stopAnyOngoingSpeech`), so no
/// teardown flag is needed to suppress it. The chat's Stop opens the next
/// turn in the same call, on the running engine.
@MainActor
final class VoiceReplySilencingTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("VoiceReplySilencingTests-\(UUID().uuidString)", isDirectory: true)

    private func wiredPair() -> (VoiceConversationController, AssistantViewModel) {
        addTeardownBlock { [directory] in
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
        let dependencies = AppDependencies()
        let controller = VoiceConversationController(services: VoiceServices(dependencies))
        dependencies.overrides.voiceConversationController = controller
        let viewModel = AssistantViewModel(
            services: ChatServices(dependencies),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        dependencies.overrides.assistantViewModel = viewModel
        return (controller, viewModel)
    }

    func testSilencingTheReplyLeavesTheStateAlone() {
        let (controller, _) = wiredPair()
        controller.state = .speaking
        controller.activeAssistantIndex = 1
        let generation = controller.responseSpeakGeneration
        controller.silenceSpokenReply()
        XCTAssertEqual(controller.responseSpeakGeneration, generation + 1)
        XCTAssertNil(controller.activeAssistantIndex)
        XCTAssertEqual(controller.state, .speaking, "no listening restart from here")
    }

    func testCancelStreamLeavesVoiceAlone() {
        let (controller, viewModel) = wiredPair()
        controller.activeAssistantIndex = 1
        viewModel.cancelStream()
        XCTAssertEqual(controller.activeAssistantIndex, 1)
        viewModel.cancel()
        XCTAssertNil(controller.activeAssistantIndex, "the chat's Stop silences voice too")
    }

    func testEndingVoiceWhileSpeakingGoesIdle() {
        let (controller, _) = wiredPair()
        controller.state = .speaking
        controller.activeAssistantIndex = 1
        let generation = controller.recognitionTaskGeneration
        controller.stop()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNil(controller.activeAssistantIndex)
        XCTAssertEqual(controller.recognitionTaskGeneration, generation, "ending voice opened a new recognition task")
    }

    /// The chat's Stop while voice speaks reopens the mic before it returns:
    /// a fresh recognition request and `.listening`, with no deferred restart.
    func testChatStopWhileSpeakingListensInTheSameCall() {
        let (controller, viewModel) = wiredPair()
        controller.recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        // A running engine with echo cancellation, so the turn reopens on that
        // engine rather than rebuilding one, which needs a microphone.
        controller.speechOutput = FakeSpeechOutput()
        controller.enginePhase = .running
        controller.voiceProcessingOn = true
        controller.state = .speaking
        controller.activeAssistantIndex = 1
        let generation = controller.recognitionTaskGeneration
        viewModel.cancel()
        XCTAssertEqual(controller.state, .listening)
        if controller.recognizer != nil {
            XCTAssertEqual(controller.recognitionTaskGeneration, generation + 1)
        }
        controller.recognitionTask?.cancel()
        controller.stop()
    }
}
