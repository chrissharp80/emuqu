import AVFoundation
import Foundation

/// What the conversation learns from its speech output.
@MainActor
protocol SpeechPlaybackObserver: AnyObject {
    /// Audio began to play after a moment with nothing scheduled.
    func speechPlaybackStarted()
    /// The last of `utterance`'s audio was played back, or the utterance
    /// ended without any to play.
    func speechUtterancePlayedBack(_ utterance: ObjectIdentifier)
}

/// Everything the voice conversation speaks goes through one output, so
/// every "is speech still playing?" question has one answer.
@MainActor
protocol SpeechOutput: AnyObject {
    /// True while speech is rendering, scheduled or playing.
    var hasUnplayedAudio: Bool { get }
    /// True while the output is connected and playing, and no line since the
    /// connection was spoken outside the voice engine.
    var playsThroughEngine: Bool { get }
    /// Speaks `utterance`; false when it could not be queued at all.
    func speak(_ utterance: AVSpeechUtterance) -> Bool
    /// Whether `utterance` is being rendered into the voice engine.
    func isRendering(_ utterance: ObjectIdentifier) -> Bool
    /// The synthesizer reported `utterance` finished or cancelled. True when
    /// this output owns its completion (it reports the played-back moment
    /// itself); false for an utterance the synthesizer played on its own.
    func utteranceEnded(_ utterance: ObjectIdentifier) -> Bool
    /// Stops all speech; nothing scheduled before this call is reported.
    func cancel()
    /// Connects playback to the voice engine. False leaves speech on the
    /// synthesizer's own output.
    func connect(to engine: AVAudioEngine) -> Bool
    /// Starts the player once the engine runs.
    func startPlayback()
    /// Stops speech and lets go of the engine.
    func disconnect()
}

/// Speaks the conversation's lines through the voice engine, so the engine's
/// voice processing can take the app's own speech out of the microphone
/// signal (`AVAudioIONode.h`: voice processing needs both the input and the
/// output node of one engine).
///
/// Connected (`connect(to:)`), each utterance is rendered with
/// `AVSpeechSynthesizer.write`, converted to the player's format with one
/// converter per utterance and input format, and scheduled on an
/// `AVAudioPlayerNode` with a played-back completion. The end of an
/// utterance's rendering is the first of two signals: a zero-length buffer or
/// the synthesizer's `didFinish`. An utterance whose rendering produced no
/// PCM audio is spoken with `speak()` instead, so it is still heard.
/// Not connected (voice idle, or the player could not be connected), lines
/// are spoken with `speak()`.
///
/// Every scheduling and completion runs on the main actor; buffers and
/// completions carry the playback generation they belong to, and `cancel()`
/// starts a new one (`SpeechPlaybackLedger`).
@MainActor
final class SpeechPlaybackSink: SpeechOutput {
    private struct Render {
        let utterance: AVSpeechUtterance
        let generation: Int
        var converter: AVAudioConverter?
        var renderEnded = false
    }

    private struct Fallback {
        let spoken: AVSpeechUtterance
        let original: AVSpeechUtterance
    }

    weak var observer: (any SpeechPlaybackObserver)?
    private let synthesizer: AVSpeechSynthesizer
    private let player = AVAudioPlayerNode()
    private var playerFormat: AVAudioFormat?
    private var ledger = SpeechPlaybackLedger()
    private var renders: [ObjectIdentifier: Render] = [:]
    /// Utterances spoken with `speak()` because writing them produced no
    /// audio, by the identity of the copy that is spoken.
    private var fallbacks: [ObjectIdentifier: Fallback] = [:]
    /// A line was spoken with `speak()` since the last connection, so its
    /// audio was not in the engine's voice processing.
    private var spokeOutsideEngine = false

    /// Frames added to each converted buffer's computed size, the margin the
    /// voice design sets for the resampler's rounding. Input the output
    /// cannot hold stays in the converter and comes out with the next buffer
    /// or the drain.
    static let conversionHeadroomFrames: AVAudioFrameCount = 64
    /// Frames one drain pass can hold; the drain repeats until the converter
    /// is empty.
    static let drainCapacityFrames: AVAudioFrameCount = 4_096

    init(synthesizer: AVSpeechSynthesizer) {
        self.synthesizer = synthesizer
    }

    var hasUnplayedAudio: Bool {
        ledger.hasUnplayedAudio || !fallbacks.isEmpty || synthesizer.isSpeaking
    }

    var playsThroughEngine: Bool {
        playerFormat != nil && !spokeOutsideEngine
    }

    func isRendering(_ utterance: ObjectIdentifier) -> Bool { renders[utterance] != nil }

    func speak(_ utterance: AVSpeechUtterance) -> Bool {
        guard playerFormat != nil else { return speakDirectly(utterance) }
        let id = ObjectIdentifier(utterance)
        let generation = ledger.beginWrite(id)
        renders[id] = Render(utterance: utterance, generation: generation)
        var writeErr: NSError?
        let block = Self.renderedBufferBlock(utterance: id, generation: generation, sink: self)
        if FRSafeWriteUtterance(synthesizer, utterance, block, &writeErr) { return true }
        debugLog("[VoiceConv] tts sink: write failed (\(writeErr?.localizedDescription ?? "?")), falling back to speak()", level: .warning)
        renders[id] = nil
        _ = ledger.renderEnded(id, generation: generation)
        return speakDirectly(utterance)
    }

    func utteranceEnded(_ utterance: ObjectIdentifier) -> Bool {
        if let fallback = fallbacks.removeValue(forKey: utterance) {
            observer?.speechUtterancePlayedBack(ObjectIdentifier(fallback.original))
            return true
        }
        guard let render = renders[utterance] else { return false }
        guard !render.renderEnded else {
            renders[utterance] = nil
            return true
        }
        endRender(utterance, generation: render.generation)
        renders[utterance] = nil
        return true
    }

    func cancel() {
        ledger.cancel()
        renders.removeAll()
        fallbacks.removeAll()
        var stopErr: NSError?
        if !FRSafeStopSpeaking(synthesizer, .immediate, &stopErr) {
            debugLog("[VoiceConv] tts sink: stopSpeaking failed: \(stopErr?.localizedDescription ?? "?")", level: .warning)
        }
        guard playerFormat != nil else { return }
        stopPlayer()
        startPlayback()
    }

    func connect(to engine: AVAudioEngine) -> Bool {
        let rate = engine.outputNode.inputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            debugLog("[VoiceConv] tts sink: output node has no usable rate (\(rate) Hz) — replies use speak()", level: .warning)
            playerFormat = nil
            return false
        }
        var connectErr: NSError?
        guard FRSafeConnectPlayer(engine, player, format, &connectErr) else {
            debugLog("[VoiceConv] tts sink: player not connected (\(connectErr?.localizedDescription ?? "?")) — replies use speak()", level: .warning)
            playerFormat = nil
            return false
        }
        playerFormat = format
        spokeOutsideEngine = false
        debugLog("[VoiceConv] tts sink: player connected at \(Int(rate)) Hz")
        return true
    }

    func startPlayback() {
        guard playerFormat != nil else { return }
        var playErr: NSError?
        guard !FRSafePlayerPlay(player, &playErr) else { return }
        debugLog("[VoiceConv] tts sink: player did not start (\(playErr?.localizedDescription ?? "?")) — replies use speak()", level: .warning)
        playerFormat = nil
    }

    func disconnect() {
        cancel()
        if playerFormat != nil { stopPlayer() }
        playerFormat = nil
    }

    // MARK: - Rendering

    /// The synthesizer calls this on its own thread for every rendered
    /// buffer. The buffer is copied before the call returns (the synthesizer
    /// may reuse its storage) and handled on the main actor. A zero-length
    /// buffer is an end-of-utterance signal. Built in a nonisolated context
    /// so the block does not take the main actor's isolation, which Swift
    /// asserts on entry.
    nonisolated private static func renderedBufferBlock(
        utterance: ObjectIdentifier, generation: Int, sink: SpeechPlaybackSink
    ) -> (AVAudioBuffer) -> Void {
        { [weak sink] buffer in Self.forward(buffer, utterance: utterance, generation: generation, to: sink) }
    }

    /// One rendered buffer, on the synthesizer's thread, to the main actor,
    /// its audio copied into values before the callback returns.
    nonisolated private static func forward(
        _ buffer: AVAudioBuffer, utterance: ObjectIdentifier, generation: Int, to sink: SpeechPlaybackSink?
    ) {
        guard let pcm = buffer as? AVAudioPCMBuffer else {
            Task { @MainActor in sink?.noteNonPCMBuffer(utterance) }
            return
        }
        guard pcm.frameLength > 0 else {
            Task { @MainActor in sink?.endRenderSignal(utterance, generation: generation) }
            return
        }
        let audio = RenderedAudio(pcm)
        Task { @MainActor in sink?.receive(audio, utterance: utterance, generation: generation) }
    }

    private func noteNonPCMBuffer(_ utterance: ObjectIdentifier) {
        guard renders[utterance] != nil else { return }
        debugLog("[VoiceConv] tts sink: write delivered a non-PCM buffer — skipped", level: .warning)
    }

    /// A zero-length buffer: rendering ended. The entry stays until the
    /// synthesizer's own `didFinish` arrives, so that second signal is
    /// recognized as this utterance's.
    private func endRenderSignal(_ utterance: ObjectIdentifier, generation: Int) {
        guard let render = renders[utterance], render.generation == generation, !render.renderEnded else { return }
        endRender(utterance, generation: generation)
        renders[utterance]?.renderEnded = true
    }

    /// The utterance's audio has all been handed over: the converter's tail
    /// is scheduled, then the ledger says what is left.
    private func endRender(_ utterance: ObjectIdentifier, generation: Int) {
        drainConverter(of: utterance, generation: generation)
        renders[utterance]?.converter = nil
        switch ledger.renderEnded(utterance, generation: generation) {
        case .ignored, .stillPlaying: break
        case .playedBack: reportPlayedBack(utterance)
        case .producedNoAudio: speakInstead(utterance)
        }
    }

    private func receive(_ audio: RenderedAudio, utterance: ObjectIdentifier, generation: Int) {
        guard generation == ledger.generation, renders[utterance] != nil, let format = playerFormat,
              let buffer = audio.buffer() else { return }
        if renders[utterance]?.converter?.inputFormat != buffer.format {
            drainConverter(of: utterance, generation: generation)
            renders[utterance]?.converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter = renders[utterance]?.converter else {
            debugLog("[VoiceConv] tts sink: no converter from \(buffer.format) — buffer skipped", level: .warning)
            return
        }
        guard let converted = Self.convert(buffer, with: converter) else { return }
        schedule(converted, utterance: utterance, generation: generation)
    }

    private func drainConverter(of utterance: ObjectIdentifier, generation: Int) {
        guard let converter = renders[utterance]?.converter else { return }
        for tail in Self.drained(converter) {
            schedule(tail, utterance: utterance, generation: generation)
        }
    }

    // MARK: - Playback

    private func schedule(_ buffer: AVAudioPCMBuffer, utterance: ObjectIdentifier, generation: Int) {
        guard buffer.frameLength > 0 else { return }
        let started = ledger.bufferScheduled(utterance, generation: generation)
        var scheduleErr: NSError?
        let onPlayedBack = Self.playedBackBlock(utterance: utterance, generation: generation, sink: self)
        guard FRSafeScheduleBufferPlayedBack(player, buffer, onPlayedBack, &scheduleErr) else {
            debugLog("[VoiceConv] tts sink: scheduleBuffer failed: \(scheduleErr?.localizedDescription ?? "?")", level: .warning)
            bufferPlayedBack(utterance, generation: generation)
            return
        }
        if started { observer?.speechPlaybackStarted() }
    }

    /// The player calls this on a non-main thread; the completion is
    /// handled on the main actor, where every other player call is made.
    nonisolated private static func playedBackBlock(
        utterance: ObjectIdentifier, generation: Int, sink: SpeechPlaybackSink
    ) -> () -> Void {
        { [weak sink] in
            Task { @MainActor [weak sink] in sink?.bufferPlayedBack(utterance, generation: generation) }
        }
    }

    private func bufferPlayedBack(_ utterance: ObjectIdentifier, generation: Int) {
        guard ledger.bufferPlayedBack(utterance, generation: generation) else { return }
        reportPlayedBack(utterance)
    }

    private func reportPlayedBack(_ utterance: ObjectIdentifier) {
        if !ledger.hasUnplayedAudio {
            debugLog("[VoiceConv] tts sink: responsePlayedBack gen=\(ledger.generation)")
        }
        observer?.speechUtterancePlayedBack(utterance)
    }

    // MARK: - speak() paths

    private func speakDirectly(_ utterance: AVSpeechUtterance) -> Bool {
        var speakErr: NSError?
        guard !FRSafeSpeak(synthesizer, utterance, &speakErr) else { return true }
        debugLog("[VoiceConv] synthesizer.speak failed: \(speakErr?.localizedDescription ?? "?")", level: .warning)
        return false
    }

    /// Writing `utterance` produced no audio: speak a copy instead, so the
    /// line is still heard. When even that fails, the line is reported as
    /// played back, so the conversation does not wait for it.
    private func speakInstead(_ utterance: ObjectIdentifier) {
        debugLog("[VoiceConv] tts sink: write produced no PCM, falling back to speak()", level: .warning)
        spokeOutsideEngine = true
        guard let original = renders[utterance]?.utterance,
              let copy = original.copy() as? AVSpeechUtterance,
              speakDirectly(copy)
        else { return reportPlayedBack(utterance) }
        fallbacks[ObjectIdentifier(copy)] = Fallback(spoken: copy, original: original)
    }

    private func stopPlayer() {
        var stopErr: NSError?
        if !FRSafePlayerStop(player, &stopErr) {
            debugLog("[VoiceConv] tts sink: player stop failed: \(stopErr?.localizedDescription ?? "?")", level: .warning)
        }
    }

    // MARK: - Conversion

    /// Output frames for `frames` input frames converted from `inRate` to
    /// `outRate`, rounded up, plus `conversionHeadroomFrames`. Upsampling
    /// (a 22.05 or 24 kHz voice to a 48 kHz output) needs more frames out
    /// than came in.
    static func outputCapacity(frames: AVAudioFrameCount, from inRate: Double, to outRate: Double) -> AVAudioFrameCount {
        guard inRate > 0 else { return conversionHeadroomFrames }
        return AVAudioFrameCount((Double(frames) * outRate / inRate).rounded(.up)) + conversionHeadroomFrames
    }

    /// One buffer through the utterance's converter. The converter keeps a
    /// short tail for its filter, given up by `drained` at the end.
    private static func convert(_ input: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let capacity = outputCapacity(frames: input.frameLength, from: input.format.sampleRate, to: converter.outputFormat.sampleRate)
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        var error: NSError?
        let feeder = UnsafeAVConverterFeeder(buffer: input)
        let status = converter.convert(to: output, error: &error) { @Sendable _, outStatus in
            feeder.next(outStatus)
        }
        guard status != .error else {
            debugLog("[VoiceConv] tts sink: conversion failed: \(error?.localizedDescription ?? "?")", level: .warning)
            return nil
        }
        return output
    }

    /// What `converter` still holds, once told the input has ended.
    private static func drained(_ converter: AVAudioConverter) -> [AVAudioPCMBuffer] {
        var tails: [AVAudioPCMBuffer] = []
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: drainCapacityFrames) else { return tails }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { @Sendable _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if output.frameLength > 0 { tails.append(output) }
            guard status == .haveData, output.frameLength > 0 else { return tails }
        }
    }
}

/// A rendered buffer's audio as values, so it can cross from the
/// synthesizer's thread to the main actor: the stream description, the
/// frame count and each channel buffer's bytes, copied before the
/// synthesizer's callback returns (it may reuse its storage).
struct RenderedAudio: Sendable {
    let description: AudioStreamBasicDescription
    let frameLength: AVAudioFrameCount
    let channels: [Data]

    init(_ pcm: AVAudioPCMBuffer) {
        description = pcm.format.streamDescription.pointee
        frameLength = pcm.frameLength
        channels = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: pcm.audioBufferList)).map { buffer in
            guard let bytes = buffer.mData else { return Data() }
            return Data(bytes: bytes, count: Int(buffer.mDataByteSize))
        }
    }

    /// A buffer holding the same audio, in a format built from the same
    /// stream description; nil when the format or buffer cannot be made.
    func buffer() -> AVAudioPCMBuffer? {
        var streamDescription = description
        guard let format = AVAudioFormat(streamDescription: &streamDescription),
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else { return nil }
        copy.frameLength = frameLength
        let list = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard list.count == channels.count else { return nil }
        for (index, bytes) in channels.enumerated() {
            list[index].mDataByteSize = Self.fill(list[index], with: bytes)
        }
        return copy
    }

    /// Copies `bytes` into the channel buffer, up to its size; the byte count copied.
    private static func fill(_ channel: AudioBuffer, with bytes: Data) -> UInt32 {
        guard let destination = channel.mData else { return channel.mDataByteSize }
        let count = min(bytes.count, Int(channel.mDataByteSize))
        bytes.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            memcpy(destination, base, count)
        }
        return UInt32(count)
    }
}
