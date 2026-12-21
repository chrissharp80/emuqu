// `@preconcurrency` on AVFoundation: silences two
// Swift 6 strict-concurrency warnings that aren't real bugs at our
// usage shape:
//   1. AVFAudio types (AVAudioPCMBuffer, AVAudioConverter) are
//      pre-Swift-Concurrency Apple frameworks; their `Sendable`
//      annotations are inferred conservatively.
//   2. The `AVAudioConverterInputBlock` closure passed to
//      `converter.convert(to:error:withInputFrom:)` is typed
//      `@Sendable` by the framework but executes SYNCHRONOUSLY on
//      the calling thread inside `convert(...)` — so the
//      `AVAudioPCMBuffer` capture (from the for-loop variable) is
//      never crossed across actors in practice. Adding
//      `@preconcurrency` accepts the framework's own concurrency
//      typing rather than re-asserting it on our side.
@preconcurrency import AVFoundation
import Foundation
// `@preconcurrency`: the WhisperKit pipeline object predates Sendable.
@preconcurrency import WhisperKit

// MARK: - WhisperKit STT bridge
//
// Open-source on-device speech-to-text backed by Argmax's CoreML port
// of OpenAI Whisper (`https://github.com/argmaxinc/WhisperKit`).
//
// Architectural shape:
//
//   • The AVAudioEngine tap in `VoiceConversationController` already
//     captures PCM buffers at the device's input format. When the user
//     has selected `STTProviderKind.whisperKit`, those buffers are
//     forwarded HERE (via `appendAudio(_:)`) instead of going into
//     `SFSpeechAudioBufferRecognitionRequest.append`.
//
//   • Whisper's transcription model is per-utterance, not streaming.
//     We accumulate buffers across the user's spoken turn, and on
//     end-of-turn (VAD silence triggers `transcribeAndReset()`) we
//     write the accumulated audio to a temp WAV, hand it to
//     WhisperKit, and return the final string.
//
//   • The model loads when a voice session starts with WhisperKit
//     selected. The first session per app install pays a one-time model
//     download (`WhisperModelStore`); subsequent sessions reuse the files.
//     Loading runs in a separate task so the audio capture path is never
//     blocked.
//
//   • The model is English-only (`base.en`). `STTProviderKind.effective`
//     routes every other app language to Apple's recognizer.
//
//   • Apple's `SFSpeechRecognizer` remains the fallback. If WhisperKit
//     fails to load OR transcribe, the controller silently falls
//     through to Apple's path — voice mode never goes dark.
//
// Limitations vs Apple:
//
//   • No live partial transcripts. Nothing appears during the
//     WhisperKit await; the full result lands at once.
//     For a 6-second utterance the wait is typically ~0.5–1.5 s on an
//     A14+ device with the `base.en` model.
//   • No per-word timing. The fact catalog's transcript-stamping
//     features (which Apple provides via
//     `SFSpeechRecognitionResult.bestTranscription.segments`) are
//     unavailable on the WhisperKit path.
//
// Privacy: all transcription happens on-device. No audio leaves the
// phone. The model, pinned to one Hugging Face commit and checked file by
// file against SHA-256 hashes built into the app (`WhisperModelManifest`),
// is downloaded on first use into Application Support; WhisperKit itself
// downloads nothing.

@MainActor
final class WhisperKitSTTBridge {
    static let shared = WhisperKitSTTBridge()

    /// True once the model has loaded successfully. Until then the voice
    /// session transcribes with Apple's recognizer.
    private(set) var modelReady: Bool = false

    /// The loaded WhisperKit pipeline. Nil until the first
    /// `prepareModelIfNeeded()` load succeeds.
    private var pipeline: WhisperKit?

    /// Buffers collected during the current spoken turn. Cleared on
    /// `transcribeAndReset()`. Buffers are kept in their original
    /// AVAudioPCMBuffer form (preserved sample rate + channel
    /// layout) until transcription time, when they are mixed-down
    /// to mono 16 kHz and written as WAV.
    private var pendingBuffers: [AVAudioPCMBuffer] = []

    private init() {}

    // MARK: - Lifecycle

    /// Kick off the model load if it hasn't started. Idempotent. Returns
    /// immediately; the download and load run in a task.
    func prepareModelIfNeeded() {
        guard pipeline == nil, !isLoading else { return }
        isLoading = true
        Task { @MainActor in
            do {
                self.pipeline = try await Self.loadPinnedModel()
                self.modelReady = true
                debugLog("[WhisperKit] model '\(WhisperModelManifest.modelFolder)' loaded")
                Self.removeUnpinnedDownload()
            } catch {
                debugLog("[WhisperKit] model load failed: \(error)", level: .warning)
            }
            self.isLoading = false
        }
    }

    /// The pinned model, its files downloaded and checked first
    /// (`WhisperModelStore`), loaded with WhisperKit's own download off.
    private static func loadPinnedModel() async throws -> WhisperKit {
        let store = try WhisperModelStore.live()
        try await store.ensureFiles()
        return try await WhisperKit(WhisperKitConfig(
            modelFolder: store.modelFolder.path, tokenizerFolder: store.tokenizerFolder,
            verbose: false, load: true, download: false
        ))
    }

    /// Removes the copy earlier builds let WhisperKit download, unpinned,
    /// into `Documents/huggingface`, which iCloud backups included.
    private static func removeUnpinnedDownload() {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let legacy = documents.appending(path: "huggingface")
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }
        do {
            try FileManager.default.removeItem(at: legacy)
            debugLog("[WhisperKit] removed the unpinned model copy in Documents")
        } catch {
            debugLog("[WhisperKit] could not remove the unpinned model copy in Documents: \(error)", level: .warning)
        }
    }

    private var isLoading = false

    // MARK: - Audio collection

    /// Forward a PCM buffer from the AVAudioEngine tap. No-op when the
    /// model isn't loaded yet — while it downloads, the controller keeps
    /// transcribing with Apple's recognizer (it checks `modelReady`), and
    /// later turns use WhisperKit.
    ///
    /// The buffer must be one the caller owns, not the tap's pooled buffer:
    /// the only caller, `VoiceAudioPipeline.consumeMicBuffer`, receives a
    /// copy `deepCopyPCMBuffer` made on the tap thread and only reads it
    /// afterwards, so it is kept as is rather than copied a second time.
    func appendAudio(_ buffer: AVAudioPCMBuffer) {
        guard modelReady, pipeline != nil else { return }
        pendingBuffers.append(buffer)
        capPendingBuffers()
    }

    /// Bound accumulated audio to 60 s at whatever rate the tap delivers.
    /// End-of-turn VAD normally drains `pendingBuffers` well before this,
    /// but if VAD never fires (sustained wind/noise — the exact condition
    /// WhisperKit targets) the buffer would grow without limit (~192 KB/s at
    /// 48 kHz) and jetsam-kill the app mid-turn. The Apple path bounds this
    /// with `maxTurnDurationSec`; this mirrors it.
    private func capPendingBuffers() {
        let maxSeconds = 60.0
        let seconds = { (buffer: AVAudioPCMBuffer) in Double(buffer.frameLength) / max(buffer.format.sampleRate, 1) }
        var total = pendingBuffers.reduce(0.0) { $0 + seconds($1) }
        while total > maxSeconds, pendingBuffers.count > 1 {
            total -= seconds(pendingBuffers.removeFirst())
        }
    }

    /// Drop any pending buffers without transcribing. Call when the
    /// user starts a fresh turn or when voice mode tears down.
    func reset() {
        pendingBuffers.removeAll()
    }

    /// Transcribe everything collected since the last reset, return
    /// the text, and clear the buffer. Throws if the model isn't
    /// loaded or if WhisperKit returns an error. Caller is expected
    /// to fall back to the Apple path on throw.
    func transcribeAndReset() async throws -> String {
        guard let pipeline else {
            throw STTBridgeError.modelNotLoaded
        }
        let buffersSnapshot = pendingBuffers
        pendingBuffers.removeAll()
        guard !buffersSnapshot.isEmpty else {
            return ""
        }
        // Mix down + downsample to the 16 kHz samples WhisperKit takes.
        let samples = try Self.monoSamples16k(buffersSnapshot)
        let results: [TranscriptionResult] = try await pipeline.transcribe(audioArray: samples)
        let text = results.first?.text ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Mixdown
    //
    // WhisperKit takes 16 kHz mono Float samples (`transcribe(audioArray:)`).
    // Our AVAudioEngine tap delivers whatever the device's input format is
    // (typically 44.1 or 48 kHz, 1–2 channels). Convert with AVAudioConverter
    // into the target format and collect the samples in memory.

    /// The sample rate `transcribe(audioArray:)` expects (WhisperKit 0.18.0,
    /// `WhisperKit.transcribe(audioArray:)` doc: "16khz raw float audio samples").
    static let whisperSampleRate: Double = 16_000

    /// The buffers as one array of 16 kHz mono samples.
    ///
    /// No force-unwrap on the AVAudioFormat init: `AVAudioFormat.init?` is
    /// documented to return nil, so a typed error is thrown instead and the
    /// bridge degrades to the Apple recognizer fallback.
    static func monoSamples16k(_ buffers: [AVAudioPCMBuffer]) throws -> [Float] {
        guard !buffers.isEmpty else { throw STTBridgeError.emptyAudio }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: whisperSampleRate, channels: 1, interleaved: false
        ) else { throw STTBridgeError.converterUnavailable }
        var samples: [Float] = []
        try appendConverted(buffers, to: &samples, format: targetFormat)
        return samples
    }

    /// One converter per input format: a route change mid-turn that changes
    /// the tap's format starts a fresh converter instead of feeding the old
    /// one buffers in a format it was not built for. Each converter is
    /// drained once its last buffer is in (`drain`), so the end of the
    /// utterance is kept too.
    private static func appendConverted(_ buffers: [AVAudioPCMBuffer], to samples: inout [Float], format targetFormat: AVAudioFormat) throws {
        var converter: AVAudioConverter?
        for input in buffers {
            if converter?.inputFormat != input.format {
                converter = try freshConverter(replacing: converter, from: input.format, to: targetFormat, samples: &samples)
            }
            guard let active = converter else { throw STTBridgeError.converterUnavailable }
            guard let output = try convert(input, with: active, to: targetFormat) else { continue }
            append(output, to: &samples)
        }
        if let converter { try drain(converter, to: &samples, format: targetFormat) }
    }

    /// A converter for `format`, after draining the one it replaces.
    private static func freshConverter(
        replacing finished: AVAudioConverter?,
        from format: AVAudioFormat,
        to targetFormat: AVAudioFormat,
        samples: inout [Float]
    ) throws -> AVAudioConverter? {
        if let finished { try drain(finished, to: &samples, format: targetFormat) }
        return AVAudioConverter(from: format, to: targetFormat)
    }

    /// Appends a mono Float32 buffer's frames.
    private static func append(_ buffer: AVAudioPCMBuffer, to samples: inout [Float]) {
        guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// Frames one drain pass can hold: 256 ms at 16 kHz, far more than a
    /// sample-rate converter keeps back.
    private static let drainCapacity: AVAudioFrameCount = 4_096

    /// Appends what `converter` still holds of the buffers already fed. A
    /// sample-rate converter keeps a short tail of each input back for its
    /// filter and gives it up only when told the input has ended; without
    /// this the last few milliseconds of every utterance would be lost.
    /// Called once per converter, after its last buffer: once told
    /// end-of-stream it converts nothing more.
    private static func drain(_ converter: AVAudioConverter, to samples: inout [Float], format targetFormat: AVAudioFormat) throws {
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: drainCapacity) else { return }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { @Sendable _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error { throw error ?? STTBridgeError.conversionFailed }
            append(output, to: &samples)
            guard status == .haveData, output.frameLength > 0 else { return }
        }
    }

    /// Convert one captured buffer to the Whisper format. The output buffer is
    /// allocated at the input's capacity: Whisper input is 16 kHz and our tap
    /// is up to 48 kHz, so the converted size is bounded by the input size.
    /// Nil when that allocation fails.
    ///
    /// `@preconcurrency import` does not hide this
    /// one: the input-block parameter is `@Sendable` in the SDK
    /// and captures `input` (AVAudioPCMBuffer, not Sendable) plus
    /// `didFeed` (mutated across calls). Both are wrapped in an
    /// explicitly-unchecked-Sendable box. The closure runs
    /// SYNCHRONOUSLY on the calling thread inside `convert(...)`,
    /// so there's no real concurrency to police — the unchecked
    /// box just acknowledges that for the type checker.
    private static func convert(
        _ input: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        to targetFormat: AVAudioFormat
    ) throws -> AVAudioPCMBuffer? {
        guard let output = AVAudioPCMBuffer(
            pcmFormat: targetFormat, frameCapacity: input.frameCapacity
        ) else { return nil }
        var error: NSError?
        let feeder = UnsafeAVConverterFeeder(buffer: input)
        let status = converter.convert(to: output, error: &error) { @Sendable _, outStatus in
            feeder.next(outStatus)
        }
        if status == .error { throw error ?? STTBridgeError.conversionFailed }
        return output
    }
}

/// Single-shot feeder for `AVAudioConverter.convert`'s
/// input block. Holds one source buffer and yields it once, then
/// reports no data for now. Not end-of-stream: one converter serves every
/// buffer of the utterance, and once told end-of-stream it converts nothing
/// more, which would leave Whisper only the first ~21 ms of each utterance.
/// Also feeds `SpeechPlaybackSink`'s per-utterance converter. Marked `@unchecked
/// Sendable` because the convert block is synchronous: even though
/// the SDK types the block `@Sendable`, it's invoked on the calling
/// thread inside `convert(...)` and never escapes, so the captured
/// `AVAudioPCMBuffer` is never shared concurrently in practice.
final class UnsafeAVConverterFeeder: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private var didFeed = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        if didFeed {
            outStatus.pointee = .noDataNow
            return nil
        }
        didFeed = true
        outStatus.pointee = .haveData
        return buffer
    }
}

// MARK: - Errors

enum STTBridgeError: LocalizedError {
    case modelNotLoaded
    case emptyAudio
    case converterUnavailable
    case conversionFailed

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded: return String(localized: "WhisperKit model isn't loaded yet — try again in a moment.", bundle: LanguageManager.appBundle)
        case .emptyAudio: return String(localized: "No audio captured for this turn.", bundle: LanguageManager.appBundle)
        case .converterUnavailable: return String(localized: "Couldn't create the 16 kHz mono converter.", bundle: LanguageManager.appBundle)
        case .conversionFailed: return String(localized: "Audio conversion to 16 kHz failed.", bundle: LanguageManager.appBundle)
        }
    }
}
