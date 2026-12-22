// Each microphone buffer after the tap: the realtime-safe copy, feeding the
// recognizer and WhisperKit, the RMS meter and the voice-activity detector.

import AVFoundation
import Foundation
import Speech
import UIKit

extension VoiceAudioPipeline {
    @MainActor
    func consumeMicBuffer(_ bufferCopy: AVAudioPCMBuffer) {
        controller.recognitionRequest?.append(bufferCopy)
        // Only the user's turn: fed in every state, the bridge also took in
        // the assistant's own speech and transcribed it with the next turn.
        if controller.useWhisperKitForCurrentSession, controller.state == .listening {
            controller.services.whisperKitSTTBridge.appendAudio(bufferCopy)
        }
        auditBufferActivity(bufferCopy)
    }

    /// Deep-copy a PCM buffer captured in a realtime audio tap so it
    /// survives being read after the tap callback returns (the engine
    /// reuses the original's backing store). `nonisolated` — it runs on
    /// the audio render thread, never the main actor. Copies the raw
    /// AudioBufferList bytes so it's format-agnostic (float or int16).
    nonisolated static func deepCopyPCMBuffer(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameCapacity) else {
            return nil
        }
        copy.frameLength = src.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: src.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }
        for i in 0 ..< srcList.count {
            guard let sData = srcList[i].mData, let dData = dstList[i].mData else { continue }
            let bytes = min(Int(srcList[i].mDataByteSize), Int(dstList[i].mDataByteSize))
            memcpy(dData, sData, bytes)
            dstList[i].mDataByteSize = UInt32(bytes)
        }
        return copy
    }

    /// Computes RMS of the buffer and updates voice-activity-detection controller.state.
    /// Drives end-of-turn detection (silence after sustained voice) without
    /// trusting the recogniser's noisy transcript.
    func auditBufferActivity(_ buffer: AVAudioPCMBuffer) {
        controller.bufferTickCount += 1
        if controller.bufferTickCount == 1 || controller.bufferTickCount % 200 == 0 {
            debugLog("[VoiceConv] tap tick #\(controller.bufferTickCount), frames=\(buffer.frameLength)")
        }
        guard let rms = Self.rms(of: buffer) else { return }
        recordBufferRMS(rms)
        // Already on the main actor: the tap block hopped here with its deep
        // copy (`makeMicTapBlock`), so VAD runs in buffer order.
        processVAD(rms: rms, at: Date())
    }

    /// Root-mean-square amplitude of the buffer's first channel, or nil when
    /// the buffer carries no float samples.
    /// `internal` so the barge-in measurement can be tested. This decides
    /// whether the user is speaking over the assistant; too sensitive and the
    /// assistant cuts itself off on room noise, too dull and it talks over the
    /// user.
    static func rms(of buffer: AVAudioPCMBuffer) -> Float? {
        guard let channelData = buffer.floatChannelData?[0] else { return nil }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        var sumSquares: Float = 0
        for i in 0 ..< frames {
            let s = channelData[i]
            sumSquares += s * s
        }
        return sqrt(sumSquares / Float(frames))
    }

    /// Running summary for diagnostics — surfaced in the recognition error
    /// log so an exported error catalog answers "was audio even flowing
    /// when Apple reported no-speech-detected?" without the full verbose
    /// log attached.
    private func recordBufferRMS(_ rms: Float) {
        controller.buffersSinceTaskStart += 1
        if rms > controller.peakRMSSinceTaskStart { controller.peakRMSSinceTaskStart = rms }
        controller.lastBufferRMS = rms
        if !controller.bufferLoggedNonSilent, rms > 0.003 {
            controller.bufferLoggedNonSilent = true
            debugLog("[VoiceConv] ✅ first non-silent audio buffer received (rms=\(String(format: "%.4f", rms)))", level: .info)
        }
    }

    /// Barge-in tracking: stamps the moment audio drops BELOW the (higher)
    /// barge-in threshold. `controller.checkForBargeIn` measures elapsed time since that
    /// stamp to require sustained loud voice.
    ///
    /// The `.speaking` branch is diagnostic — it logs when we see loud audio
    /// while the AI is speaking, so we can tell whether the mic is actually
    /// reading user voice (or just AI bleed-through) at the moment they try
    /// to interrupt.
    @MainActor
    func processVAD(rms: Float, at now: Date) {
        // Approximate buffer duration so we can tally "active voice time".
        if let last = controller.lastBufferAt {
            let dt = now.timeIntervalSince(last)
            if dt > 0, dt < 0.5, rms > controller.voiceRMSThreshold, controller.state == .listening {
                controller.totalVoiceSecondsThisTurn += dt
            }
        }
        controller.lastBufferAt = now
        if rms > controller.voiceRMSThreshold { controller.lastVoiceDetectedAt = now }
        if rms < controller.bargeInRMSThreshold {
            controller.lastSubBargeInRMSAt = now
        } else if controller.state == .speaking, controller.bufferTickCount % 5 == 0 {
            debugLog("[VoiceConv] 🔊 loud-audio during speaking: rms=\(String(format: "%.4f", rms))")
        }
    }
}
