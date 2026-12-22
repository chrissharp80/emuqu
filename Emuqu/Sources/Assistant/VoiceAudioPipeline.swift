import AudioToolbox
import AVFoundation
import Combine
import Foundation
import Speech

/// Getting the user's voice into text: the audio engine and its session, the
/// recogniser, the RMS voice-activity detector that decides when a turn has
/// ended, and the watchdogs that notice when a recognition task has quietly
/// died.
///
/// Capture and playback share one audio session and one engine; capture and
/// the engine's life live here, playback in `SpeechPlaybackSink`, and the
/// synthesizer's delegate on the controller
/// (`VoiceConversationController+Speech.swift`).
///
/// This file holds the start cue, interruption recovery and teardown. The
/// engine is in `+Engine`, the recognition task in `+Recognition`, mic
/// buffers and voice activity in `+VoiceActivity`, a user turn up to its
/// final text in `+UserTurn`, sending it in `+TranscriptDispatch`, and
/// speaking the reply in `+ReplySpeech`.
///
/// What capture reads from the controller is the conversation state machine,
/// the partial transcript, and the published properties the chat view binds
/// to. Those reads go through `controller.`.
///
/// Holds its owner strongly and is built on demand by the controller — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
@MainActor
struct VoiceAudioPipeline {
    let controller: VoiceConversationController

}

extension VoiceAudioPipeline {
    // MARK: - Voice-chat start cue
    //
    // Subtle "mic is hot" feedback the instant we flip into listening mode.
    // Matches the workout-start alert pattern in spirit (multi-modal so the
    // user learns it by feel + sound) but deliberately quieter — this fires
    // every single time the voice overlay opens, so a loud chime would be
    // annoying on repeat use. One short tone + one light haptic, no TTS.
    static let voiceStartChimeSoundID: SystemSoundID = 1057  // "Tink"

    @MainActor
    static func announceVoiceChatStart(haptics: HapticCuePlayer) {
        haptics.play(.voiceChatStarted)
        AudioServicesPlaySystemSound(voiceStartChimeSoundID)
    }

    // MARK: - Audio session interruption recovery
    //
    // Phone call, Siri, alarm, another app grabbing the mic — all trigger
    // `AVAudioSession.interruptionNotification`. Without handling the mic
    // goes dead and the chat silently breaks. iOS delivers:
    //   • .began — our audio is stopped by the system; voice tears down then,
    //     since an `.ended` is not guaranteed to follow.
    //   • .ended — when it comes, voice stays off (whatever `.shouldResume`
    //     says); the user re-taps to resume. See `handleAudioInterruption`.

    @MainActor
    func installInterruptionObserver() {
        removeInterruptionObserver() // idempotent
        controller.interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak controller] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in controller?.audio.handleAudioInterruption(typeRaw: typeRaw) }
        }
    }

    @MainActor
    func removeInterruptionObserver() {
        if let obs = controller.interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            controller.interruptionObserver = nil
        }
    }

    /// `.began` — the system pre-empted our audio (call, Siri, alarm, a
    /// non-mixing app). The engine and recognition task are dead from here,
    /// and iOS does not promise an `.ended` (another app may keep the
    /// session), so voice ends now rather than sitting in "Listening" or
    /// "Speaking" with nothing behind it until a notification that may
    /// never come.
    ///
    /// `.ended` — do NOT auto-resume voice mode. The user's
    /// context has shifted during the interruption (they took a call,
    /// answered Siri, heard an alarm). Silently resuming a voice conversation
    /// is worse UX than tearing down cleanly and showing a tap-to-resume
    /// affordance. The user regains control on purpose. Voice already ended
    /// at `.began`; stopping again is a no-op teardown.
    @MainActor
    func handleAudioInterruption(typeRaw: UInt?) {
        guard let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
        else { return }
        switch type {
        case .began:
            debugLog("[VoiceConv] audio interrupted (began) — ending voice, user must re-tap to resume")
            controller.stop()
        case .ended:
            debugLog("[VoiceConv] audio interruption ended — voice stays off until the user re-taps")
            controller.stop()
        @unknown default:
            break
        }
    }

    /// Release the coordinator claim BEFORE deactivating the
    /// session, so a spoken workout cue that holds it through
    /// `BackgroundAudioManager.activateCue()` keeps it without a category gap.
    /// The deactivation then goes through the cue manager's transition queue
    /// (`deactivateIfIdle`), which leaves the session up while a cue plays or
    /// another claimant holds it: deactivating would cut the cue off
    /// mid-sentence. `endCue(_:)` deactivates the session once it finishes.
    @MainActor
    func teardownAudioPipeline() {
        removeEngineConfigurationObserver()
        controller.enginePhase = .stopped
        controller.silenceTimer?.invalidate()
        controller.silenceTimer = nil
        controller.finalizingGeneration = nil
        controller.finalResultLatch = nil
        controller.recognitionTask?.cancel()
        controller.recognitionTask = nil
        controller.recognitionRequest?.endAudio()
        controller.recognitionRequest = nil
        controller.speechOutput.disconnect()
        stopAudioEngineSafely()
        controller.services.audioSessionCoordinator.release(.voice)
        deactivateAudioSession()
    }

    /// SafeObjC shims. Both can raise NSException on a
    /// degraded audio session; teardown happens AFTER user activity
    /// so any throw here would crash mid-action. The shim catches, and a
    /// caught failure is logged.
    @MainActor
    private func stopAudioEngineSafely() {
        var removeErr: NSError?
        if !FRSafeRemoveTap(controller.audioEngine.inputNode, 0, &removeErr) {
            debugLog("[VoiceConv] removeTap failed during teardown: \(removeErr?.localizedDescription ?? "?")", level: .warning)
        }
        guard controller.audioEngine.isRunning else { return }
        var stopErr: NSError?
        if !FRSafeAudioEngineStop(controller.audioEngine, &stopErr) {
            debugLog("[VoiceConv] audioEngine.stop failed during teardown: \(stopErr?.localizedDescription ?? "?")", level: .warning)
        }
    }

    /// Deactivate so Music / Podcasts / etc. resume on `.notifyOthersOnDeactivation`.
    /// Once, through the cue manager's queue; the outcome is logged
    /// (`AudioSessionDeactivation`). A failure is not retried: the next voice
    /// turn's `setActive(true)` reports a session that is really stuck.
    @MainActor
    private func deactivateAudioSession() {
        let manager = controller.services.backgroundAudioManager
        AudioSessionDeactivation.deactivate(owner: "VoiceConv", using: manager.deactivateIfIdle)
    }
}
