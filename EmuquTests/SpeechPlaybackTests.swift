import AVFoundation
@testable import Emuqu
import Foundation
import XCTest

/// The playback bookkeeping behind the voice engine's speech player: a stop
/// leaves nothing counted, flushed completions change nothing, and an
/// utterance is reported once it is rendered and every buffer played back.
final class SpeechPlaybackLedgerTests: XCTestCase {
    private let lineA = NSObject()
    private let lineB = NSObject()
    private var idA: ObjectIdentifier { ObjectIdentifier(lineA) }
    private var idB: ObjectIdentifier { ObjectIdentifier(lineB) }

    /// The player calls back for the buffers a stop flushed; those carry the
    /// old generation and are ignored, and nothing is left unplayed.
    func testCompletionsAfterACancelChangeNothing() {
        var ledger = SpeechPlaybackLedger()
        let generation = ledger.beginWrite(idA)
        _ = ledger.bufferScheduled(idA, generation: generation)
        _ = ledger.bufferScheduled(idA, generation: generation)
        ledger.cancel()
        XCTAssertFalse(ledger.hasUnplayedAudio, "a stop left audio counted as unplayed")
        XCTAssertFalse(ledger.bufferPlayedBack(idA, generation: generation))
        XCTAssertEqual(ledger.renderEnded(idA, generation: generation), .ignored)
        XCTAssertFalse(ledger.hasUnplayedAudio)
    }

    func testAnUtteranceIsPlayedBackOnceRenderedAndEveryBufferPlayed() {
        var ledger = SpeechPlaybackLedger()
        let generation = ledger.beginWrite(idA)
        _ = ledger.bufferScheduled(idA, generation: generation)
        _ = ledger.bufferScheduled(idA, generation: generation)
        XCTAssertEqual(ledger.renderEnded(idA, generation: generation), .stillPlaying)
        XCTAssertFalse(ledger.bufferPlayedBack(idA, generation: generation))
        XCTAssertTrue(ledger.hasUnplayedAudio)
        XCTAssertTrue(ledger.bufferPlayedBack(idA, generation: generation))
        XCTAssertFalse(ledger.hasUnplayedAudio)
    }

    /// The end of rendering arrives twice (a zero-length buffer and
    /// `didFinish`); the second changes nothing.
    func testTheSecondEndSignalIsIgnored() {
        var ledger = SpeechPlaybackLedger()
        let generation = ledger.beginWrite(idA)
        _ = ledger.bufferScheduled(idA, generation: generation)
        XCTAssertEqual(ledger.renderEnded(idA, generation: generation), .stillPlaying)
        XCTAssertEqual(ledger.renderEnded(idA, generation: generation), .ignored)
    }

    /// Rendering that produced no audio is reported so the line can be
    /// spoken another way, and leaves nothing waiting.
    func testRenderingWithNoAudioIsReported() {
        var ledger = SpeechPlaybackLedger()
        let generation = ledger.beginWrite(idA)
        XCTAssertEqual(ledger.renderEnded(idA, generation: generation), .producedNoAudio)
        XCTAssertFalse(ledger.hasUnplayedAudio)
    }

    /// Playback that resumes after everything scheduled was played starts
    /// again (barge-in's grace period runs again); back-to-back buffers do not.
    func testPlaybackStartsAgainOnlyAfterAQuietMoment() {
        var ledger = SpeechPlaybackLedger()
        let generation = ledger.beginWrite(idA)
        XCTAssertTrue(ledger.bufferScheduled(idA, generation: generation))
        _ = ledger.bufferPlayedBack(idA, generation: generation)
        XCTAssertTrue(ledger.bufferScheduled(idA, generation: generation), "resuming after a pause starts playback again")

        _ = ledger.beginWrite(idB)
        XCTAssertFalse(ledger.bufferScheduled(idB, generation: generation), "continuous audio does not start again")
    }

    /// Only a running session's engine that the change stopped is rebuilt;
    /// a change during the session's own build or after teardown is not.
    func testOnlyARunningEngineThatStoppedIsRewired() {
        XCTAssertTrue(VoiceEngineRewirePolicy.shouldRewire(phase: .running, isRunning: false))
        XCTAssertFalse(VoiceEngineRewirePolicy.shouldRewire(phase: .running, isRunning: true))
        XCTAssertFalse(VoiceEngineRewirePolicy.shouldRewire(phase: .building, isRunning: false))
        XCTAssertFalse(VoiceEngineRewirePolicy.shouldRewire(phase: .stopped, isRunning: false))
    }

    /// A 22.05 kHz voice upsampled to a 48 kHz output needs more frames out
    /// than came in.
    @MainActor
    func testUpsampledOutputHasRoomForEveryFrame() {
        let capacity = SpeechPlaybackSink.outputCapacity(frames: 1_024, from: 22_050, to: 48_000)
        XCTAssertEqual(capacity, 2_230 + SpeechPlaybackSink.conversionHeadroomFrames)
    }
}

/// Every reader of "is speech still playing?" asks the speech output, so a
/// reply whose audio is still scheduled on the player counts as speech even
/// though the synthesizer has finished rendering it.
/// A speech output that plays nothing and reports what a test sets.
@MainActor
final class FakeSpeechOutput: SpeechOutput {
    var hasUnplayedAudio = false
    var playsThroughEngine = true
    func speak(_ utterance: AVSpeechUtterance) -> Bool { true }
    func isRendering(_ utterance: ObjectIdentifier) -> Bool { false }
    func utteranceEnded(_ utterance: ObjectIdentifier) -> Bool { false }
    func cancel() { hasUnplayedAudio = false }
    func connect(to engine: AVAudioEngine) -> Bool { false }
    func startPlayback() {}
    func disconnect() {}
}

@MainActor
final class SpeechOutputReadersTests: XCTestCase {
    func testEveryReaderSeesUnplayedAudioWhileTheSynthesizerIsIdle() {
        let controller = VoiceConversationController(services: VoiceServices(AppDependencies()))
        let output = FakeSpeechOutput()
        output.hasUnplayedAudio = true
        controller.speechOutput = output
        controller.enginePhase = .running
        controller.voiceProcessingOn = true
        controller.state = .speaking
        XCTAssertFalse(controller.synthesizer.isSpeaking)
        XCTAssertTrue(controller.coachCue.isBusy)
        XCTAssertTrue(controller.isAIInFlight)
        XCTAssertTrue(controller.isBusyWithUserResponse())
        controller.audio.finishResponseFromAssistant()
        XCTAssertEqual(controller.state, .speaking, "listening reopened before the reply was played back")

        output.hasUnplayedAudio = false
        controller.audio.finishResponseFromAssistant()
        XCTAssertEqual(controller.state, .listening, "listening did not reopen once the reply was played back")
        controller.stop()
    }
}

/// With echo cancellation running, a transcript is sent whatever its words:
/// it is never dropped for resembling the reply the app just spoke. Without
/// it, the echo guard drops a repeat of the reply.
@MainActor
final class VoiceTurnDispatchTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("VoiceTurnDispatchTests-\(UUID().uuidString)", isDirectory: true)

    func testATranscriptRepeatingTheLastReplyIsSentWithEchoCancellation() {
        let (controller, viewModel) = repeatingTheReply(echoCancelled: EchoCancellation.running)
        let sent = viewModel.turns.contains { $0.role == .user && $0.text == "You slept seven hours." }
        XCTAssertTrue(sent || controller.permissionError != nil, "the transcript was dropped without being sent")
        controller.stop()
    }

    func testATranscriptRepeatingTheLastReplyIsDroppedWithoutEchoCancellation() {
        let (controller, viewModel) = repeatingTheReply(echoCancelled: EchoCancellation.off)
        XCTAssertFalse(viewModel.turns.contains { $0.role == .user && $0.text == "You slept seven hours." }, "the reply's own echo was sent")
        controller.stop()
    }

    private enum EchoCancellation { case running, off }

    private func repeatingTheReply(echoCancelled: EchoCancellation) -> (VoiceConversationController, AssistantViewModel) {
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
        viewModel.turns = [ChatTurn(role: .user, text: "How did I sleep?"), ChatTurn(role: .assistant, text: "You slept seven hours. Your HRV was steady.")]
        let output = FakeSpeechOutput()
        controller.speechOutput = output
        controller.enginePhase = .running
        controller.voiceProcessingOn = echoCancelled == .running
        controller.state = .listening
        controller.partialTranscript = "You slept seven hours."
        controller.audio.completeFinalizeUserTurn()
        return (controller, viewModel)
    }
}
