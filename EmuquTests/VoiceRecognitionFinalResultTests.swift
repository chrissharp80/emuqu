import AVFoundation
@testable import Emuqu
import Foundation
import Speech
import XCTest

/// A finalized voice turn ends the recognition task's audio and is sent with
/// the recognizer's final result; the task's later callbacks go to that wait
/// and never to the error handling that restarts recognition.
@MainActor
final class VoiceRecognitionFinalResultTests: XCTestCase {
    /// Counts what reaches the request instead of recognizing it.
    private final class CountingRequest: SFSpeechAudioBufferRecognitionRequest {
        private(set) var appendedBuffers = 0
        private(set) var audioEnded = false
        override func append(_ audioPCMBuffer: AVAudioPCMBuffer) { appendedBuffers += 1 }
        override func endAudio() { audioEnded = true }
    }

    private static let generation = 7
    private static let waitBound: TimeInterval = 5

    private func listeningController(request: SFSpeechAudioBufferRecognitionRequest) -> VoiceConversationController {
        let controller = VoiceConversationController(services: VoiceServices(AppDependencies()))
        controller.state = .listening
        controller.turnStartedAt = Date()
        controller.recognitionTaskGeneration = Self.generation
        controller.recognitionRequest = request
        controller.partialTranscript = "what's my"
        return controller
    }

    func testFinalizeEndsTheAudioAndSendsTheFinalResult() async throws {
        let request = CountingRequest()
        let controller = listeningController(request: request)
        let latch = try XCTUnwrap(controller.audio.beginAppleFinalWait())
        XCTAssertTrue(request.audioEnded)
        XCTAssertNil(controller.recognitionRequest)
        controller.audio.applyRecognition(text: "what's my HRV today", isFinal: true, error: nil, generation: Self.generation)
        let final = await latch.wait(bound: Self.waitBound)
        XCTAssertEqual(final, "what's my HRV today")
    }

    func testNoSpeechErrorAfterFinalizeSendsThePartialWithoutARestart() async throws {
        let controller = listeningController(request: CountingRequest())
        let latch = try XCTUnwrap(controller.audio.beginAppleFinalWait())
        controller.audio.applyRecognition(text: "what's my HRV", isFinal: false, error: nil, generation: Self.generation)
        let noSpeech = NSError(domain: "kAFAssistantErrorDomain", code: 1110)
        controller.audio.applyRecognition(text: nil, isFinal: false, error: noSpeech, generation: Self.generation)
        let final = await latch.wait(bound: Self.waitBound)
        XCTAssertEqual(final, "what's my HRV")
        XCTAssertEqual(controller.recognitionTaskGeneration, Self.generation, "no new recognition task")
        XCTAssertNil(controller.finalizingGeneration)
    }

    func testABufferAfterFinalizeIsNotAppended() throws {
        let request = CountingRequest()
        let controller = listeningController(request: request)
        _ = controller.audio.beginAppleFinalWait()
        controller.audio.consumeMicBuffer(try Self.silentBuffer())
        XCTAssertEqual(request.appendedBuffers, 0)
    }

    func testAWaitTheFinalNeverReachesReturnsNil() async {
        let latch = RecognitionResultLatch()
        let final = await latch.wait(bound: 0.01)
        XCTAssertNil(final)
    }

    func testAResultDeliveredBeforeTheWaitIsKept() async {
        let latch = RecognitionResultLatch()
        latch.deliver("how far did I run")
        let final = await latch.wait(bound: Self.waitBound)
        XCTAssertEqual(final, "how far did I run")
    }

    /// A task that ends on its own with an empty final while listening is
    /// replaced by a fresh one.
    func testAnEmptyFinalWhileListeningStartsAFreshTask() {
        let controller = listeningController(request: CountingRequest())
        controller.recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard controller.recognizer != nil else { return }
        controller.audio.applyRecognition(text: "", isFinal: true, error: nil, generation: Self.generation)
        XCTAssertEqual(controller.recognitionTaskGeneration, Self.generation + 1)
        controller.recognitionTask?.cancel()
    }

    private static func silentBuffer() throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        return buffer
    }
}
