import AVFoundation
@testable import Emuqu
import Foundation
import XCTest

/// The WhisperKit turn is mixed down to 16 kHz samples in memory and handed
/// to `transcribe(audioArray:)`; nothing is written to the temporary directory.
@MainActor
final class WhisperKitMixdownTests: XCTestCase {
    private static let inputRate: Double = 48_000
    private static let framesPerBuffer: AVAudioFrameCount = 4_800

    func testTwo48kBuffersBecome16kSamples() throws {
        let buffers = [try Self.sineBuffer(), try Self.sineBuffer()]
        let samples = try WhisperKitSTTBridge.monoSamples16k(buffers)
        let seconds = Double(Self.framesPerBuffer) * 2 / Self.inputRate
        let expected = seconds * WhisperKitSTTBridge.whisperSampleRate
        XCTAssertEqual(Double(samples.count), expected, accuracy: 64, "16 kHz × duration, within a converter tail")
    }

    func testMixdownWritesNoFile() throws {
        let before = try Self.temporaryFiles()
        _ = try WhisperKitSTTBridge.monoSamples16k([try Self.sineBuffer()])
        XCTAssertEqual(try Self.temporaryFiles(), before)
    }

    func testNoBuffersThrowsEmptyAudio() {
        XCTAssertThrowsError(try WhisperKitSTTBridge.monoSamples16k([]))
    }

    private static func temporaryFiles() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("whisperkit-utterance") })
    }

    private static func sineBuffer() throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesPerBuffer))
        buffer.frameLength = framesPerBuffer
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(framesPerBuffer) {
            channel[frame] = Float(sin(Double(frame) * 2 * .pi * 440 / inputRate))
        }
        return buffer
    }
}
