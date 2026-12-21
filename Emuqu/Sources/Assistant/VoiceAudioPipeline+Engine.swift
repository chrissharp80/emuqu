import AVFoundation
import Foundation
import Speech
import UIKit

// The audio engine of a voice session: activating the session, building the
// engine with voice processing and the mic tap, rebuilding it per turn or on a
// configuration change.

extension VoiceAudioPipeline {
    // MARK: - Audio pipeline lifecycle
    //
    // The pipeline (audio session + engine with its mic tap and speech player +
    // controller.recognizer) is built once per session and stays alive until
    // controller.stop(). State transitions only swap the recognition REQUEST so
    // each "turn" (user turn, or barge-in watch) gets a clean transcript.
    // Keeping the mic hot is what enables voice interrupt while TTS is playing;
    // voice processing on the same engine takes the reply's own audio out of
    // the mic signal.

    func configureAudioSessionForConversation() throws {
        // Claim through the coordinator. This is what
        // stops a spoken workout cue's `.playback` claim from
        // clobbering us mid-conversation: the coordinator picks
        // `.playAndRecord` because voice has the strict-superset claim,
        // and the cue's claim is treated as satisfied by the same session.
        // Calling `setCategory` directly here AND for the cue would give a
        // last-writer-wins clobber. A failed claim throws and holds nothing.
        try controller.services.audioSessionCoordinator.claim(.voice, mode: .conversation)
        let session = AVAudioSession.sharedInstance()
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        debugLog("[VoiceConv] audio session ready: category=\(session.category.rawValue), mode=\(session.mode.rawValue), sampleRate=\(session.sampleRate)")
    }

    @MainActor
    /// Hard-resets the engine before any node is touched.
    ///
    /// The controller is a singleton and the engine gets reused across voice
    /// sessions; its cached node formats can drift out of sync with the
    /// current AVAudioSession config (especially when the session or a
    /// different subsystem like AVSpeechSynthesizer reconfigures audio
    /// between sessions). Querying outputFormat on a stale engine can return
    /// a format that no longer matches the bus, and installTap throws
    /// "Failed to create tap due to format mismatch" — as an Obj-C exception,
    /// which Swift can't catch → hard crash. Stop + reset forces the engine
    /// to re-initialise node controller.state from the live session.
    ///
    /// Every call here goes through SafeObjC shims. Bare-Swift calls would
    /// trust that `controller.stop`, `removeTap`, and `reset` never
    /// raise NSException. They DO — when the audio session is in a degraded
    /// state (e.g. after a phone-call interruption shortly before a
    /// workout starts), any of these can
    /// raise `NSInternalInconsistencyException`. Swift's `try` doesn't catch
    /// it, so each is a latent SIGABRT on the workout-start path. All three
    /// return Swift errors via the shim and continue gracefully if the
    /// underlying call complains.
    private func resetAudioEngineSafely() {
        if controller.audioEngine.isRunning {
            var stopErr: NSError?
            if !FRSafeAudioEngineStop(controller.audioEngine, &stopErr) {
                debugLog("[VoiceConv] audioEngine.stop failed (continuing): \(stopErr?.localizedDescription ?? "?")", level: .warning)
            }
        }
        var removeTapErr: NSError?
        if !FRSafeRemoveTap(controller.audioEngine.inputNode, 0, &removeTapErr) {
            // Idempotent — "no tap to remove" surfaces as either no-op
            // or a recoverable error; either way we proceed.
            debugLog("[VoiceConv] removeTap pre-flight: \(removeTapErr?.localizedDescription ?? "no-op")", level: .info)
        }
        var resetErr: NSError?
        if !FRSafeAudioEngineReset(controller.audioEngine, &resetErr) {
            debugLog("[VoiceConv] audioEngine.reset failed (continuing): \(resetErr?.localizedDescription ?? "?")", level: .warning)
        }
    }

    /// Builds the session's engine, once per voice session (and again only
    /// after the engine stops itself on a configuration change). In order,
    /// because voice processing changes the I/O formats and can only be
    /// switched while the engine is stopped (`AVAudioIONode.h`): reset,
    /// voice processing on, formats read, the speech player connected at the
    /// output's rate, the mic tap installed, then start and play. The phase
    /// is `.building` throughout, so a configuration change the build itself
    /// causes is not taken for a route change.
    func buildSessionEngine() throws {
        guard let recognizer = controller.recognizer else { throw VoiceConversationController.VoiceError.recognizerUnavailable }
        guard recognizer.isAvailable else { throw VoiceConversationController.VoiceError.recognizerNotAvailable }
        debugLog("[VoiceConv] recognizer ready: locale=\(recognizer.locale.identifier), supportsOnDevice=\(recognizer.supportsOnDeviceRecognition)")
        controller.enginePhase = .building
        do {
            try wireSessionEngine()
        } catch {
            controller.enginePhase = .stopped
            throw error
        }
        controller.enginePhase = .running
        installEngineConfigurationObserver()
        debugLog("[VoiceConv] audioEngine.isRunning=\(controller.audioEngine.isRunning)")
    }

    /// The build steps of `buildSessionEngine`. When the speech player cannot
    /// be connected, voice processing is switched back off before the tap is
    /// installed: replies are then played outside the engine and the session
    /// runs without echo cancellation, rather than with a voice-processing
    /// unit whose output side has nothing to play.
    private func wireSessionEngine() throws {
        try activateAudioSessionForListening()
        resetAudioEngineSafely()
        let input = controller.audioEngine.inputNode
        controller.voiceProcessingOn = setVoiceProcessing(on: input, enabled: true)
        if !controller.speechOutput.connect(to: controller.audioEngine) {
            setVoiceProcessing(on: input, enabled: false)
            controller.voiceProcessingOn = false
        }
        let format = try usableInputFormat(of: input)
        controller.bufferLoggedNonSilent = false
        controller.bufferTickCount = 0
        try installMicTap(on: input, format: format)
        try prepareAudioEngine()
        try startAudioEngine()
        controller.speechOutput.startPlayback()
    }

    /// installTap fires on the audio render
    /// thread. The controller is `@MainActor`-isolated, so both
    /// `controller.recognitionRequest` and `auditBufferActivity` are MainActor
    /// state. Hop via a Task. SFSpeechAudioBufferRecognitionRequest's
    /// `.append` is documented thread-safe so the buffer arrives
    /// promptly even with the dispatch hop; the audit logger reads
    /// and updates per-tick counters that must stay on MainActor for
    /// the observers downstream.
    ///
    /// The tap fires on the realtime audio render
    /// thread; AVFoundation only guarantees `buffer`'s backing
    /// store for the SYNCHRONOUS duration of this callback. Reading
    /// it inside the `Task { @MainActor }` below runs after the
    /// callback returns, when the engine may have recycled the
    /// store — a use-after-free / torn read (corrupt RMS → broken
    /// VAD/barge-in). Deep-copy synchronously, on this thread, now.
    ///
    /// Keep it returned from here as a plain function type: written inline at
    /// the `FRSafeInstallTap` call it would take this type's main-actor
    /// isolation, which Swift 6 asserts on entry — a crash on the first buffer.
    private func makeMicTapBlock() -> (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { [weak controller] buffer, _ in
            guard let bufferCopy = Self.deepCopyPCMBuffer(buffer) else { return }
            Task { @MainActor [weak controller] in controller?.audio.consumeMicBuffer(bufferCopy) }
        }
    }

    /// Route through `FRSafeInstallTap`. `installTap` raises
    /// Objective-C `NSException` on a format-mismatch / already-
    /// tapped condition that the pre-flight `setVoiceProcessingEnabled`
    /// toggle can introduce. Swift can't catch NSException; the
    /// shim @try/@catches and returns a Swift error.
    ///
    /// Two-stage installTap. The format we read from
    /// `input.outputFormat(forBus: 0)` AFTER `setVoiceProcessingEnabled`
    /// is the format the input node will PRODUCE downstream, which on
    /// iOS 26 doesn't always match the input bus's actual current
    /// format until the engine is fully reconfigured. The mismatch
    /// raises `NSInvalidArgumentException` inside installTap and our
    /// ObjC shim catches it. Throwing and aborting the turn there
    /// leaves the controller in `now listening`
    /// state but with no tap installed, so the mic produces no audio
    /// and every later toggle re-enters the same broken state.
    ///
    /// The robust fallback is to retry with `nil` — `installTap`
    /// documents nil as "use the bus's current format," which is
    /// exactly what we want when our reading is stale. If that ALSO
    /// fails, we genuinely can't proceed and throw.
    private func installMicTap(on input: AVAudioInputNode, format: AVAudioFormat) throws {
        let tapBlock = makeMicTapBlock()
        var tapErr: NSError?
        var tapInstalled = FRSafeInstallTap(input, 0, 1024, format, tapBlock, &tapErr)
        if !tapInstalled {
            let firstReason = tapErr?.localizedDescription ?? "unknown installTap failure"
            debugLog("[VoiceConv] installTap with explicit format failed (\(firstReason)) — retrying with bus default format", level: .warning)
            tapErr = nil
            tapInstalled = FRSafeInstallTap(input, 0, 1024, nil, tapBlock, &tapErr)
        }
        guard tapInstalled else {
            let reason = tapErr?.localizedDescription ?? "unknown installTap failure"
            debugLog("[VoiceConv] installTap failed — \(reason)", level: .warning)
            throw VoiceConversationController.VoiceError.audioSessionUnavailable(reason: reason)
        }
    }

    /// Wrap `prepare()` too. Documented as non-throwing, but its graph
    /// realization can raise an NSException like the tap install does.
    /// Cheap insurance.
    private func prepareAudioEngine() throws {
        var prepErr: NSError?
        guard !FRSafePrepareAudioEngine(controller.audioEngine, &prepErr) else { return }
        removeMicTapBestEffort()
        let reason = prepErr?.localizedDescription ?? "unknown prepare failure"
        debugLog("[VoiceConv] audioEngine.prepare failed — \(reason)", level: .warning)
        throw VoiceConversationController.VoiceError.audioSessionUnavailable(reason: reason)
    }

    /// Swift `try` only catches Swift errors, and AVFAudio can raise
    /// an NSException through `startAndReturnError:` (SIGABRT).
    /// Route the call through the tiny
    /// SafeObjC shim so the exception lands in a Swift `Error`
    /// we can react to instead of aborting the process.
    ///
    /// One attempt. A start that lands in a route change fails here and
    /// the caller reports it; the engine's own configuration-change
    /// notification (`handleEngineConfigurationChange`) is what rebuilds it
    /// once the new route is up.
    private func startAudioEngine() throws {
        var startErr: NSError?
        if FRSafeStartAudioEngine(controller.audioEngine, &startErr) { return }
        removeMicTapBestEffort()
        let reason = startErr?.localizedDescription ?? "unknown failure"
        debugLog("[VoiceConv] audioEngine.start failed — \(reason)", level: .warning)
        throw VoiceConversationController.VoiceError.audioSessionUnavailable(reason: reason)
    }

    /// Best-effort cleanup so a leftover tap doesn't poison the next call
    /// (which would then crash with "tap already installed").
    ///
    /// removeTap goes through the shim too: a failure in a
    /// wedged controller.state is exactly when removeTap is most likely to also throw.
    private func removeMicTapBestEffort() {
        var removeErr: NSError?
        _ = FRSafeRemoveTap(controller.audioEngine.inputNode, 0, &removeErr)
    }

    /// Without echo cancellation the speaker's own audio can trip the input's
    /// feedback protection and leave the mic muted until the engine is
    /// rewired, so each turn rebuilds it (`ensureSessionEngine`), which also
    /// tries voice processing again.
    @MainActor
    func stopEngineForRebuild() {
        guard controller.enginePhase == .running else { return }
        debugLog("[VoiceConv] no echo cancellation this turn: rebuilding the engine")
        removeEngineConfigurationObserver()
        controller.enginePhase = .stopped
    }

    /// Builds the engine when the session has none running. A build that
    /// fails says so and ends voice.
    @MainActor
    func ensureSessionEngine() -> Bool {
        guard controller.enginePhase == .stopped else { return true }
        do {
            try buildSessionEngine()
            return true
        } catch {
            debugLog("[VoiceConv] beginUserTurn engine build failed: \(error.localizedDescription)", level: .error)
            controller.permissionError = String(localized: "Couldn't restart the mic: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
            controller.stop()
            return false
        }
    }

    // MARK: - Engine configuration change

    /// The engine stops itself when the route or hardware format changes
    /// (`AVAudioEngine.h`, `AVAudioEngineConfigurationChange`): AirPods
    /// connecting or dropping, a call ending. Observed on this engine only,
    /// handled on the main actor.
    @MainActor
    func installEngineConfigurationObserver() {
        removeEngineConfigurationObserver()
        controller.engineConfigurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: controller.audioEngine,
            queue: .main
        ) { [weak controller] _ in
            Task { @MainActor in controller?.audio.handleEngineConfigurationChange() }
        }
    }

    @MainActor
    func removeEngineConfigurationObserver() {
        guard let observer = controller.engineConfigurationObserver else { return }
        NotificationCenter.default.removeObserver(observer)
        controller.engineConfigurationObserver = nil
    }

    /// A running session's engine stopped on a configuration change: the
    /// speech in flight is cut (its completions are not relied on across the
    /// stop), and the engine is built again on the new route. A rebuild that
    /// fails says so and ends voice. A change while the session builds the
    /// engine itself, or once it is torn down, is ignored.
    @MainActor
    func handleEngineConfigurationChange() {
        let isRunning = controller.audioEngine.isRunning
        guard VoiceEngineRewirePolicy.shouldRewire(phase: controller.enginePhase, isRunning: isRunning) else {
            debugLog("[VoiceConv] engine config change ignored (phase=\(controller.enginePhase), running=\(isRunning))")
            return
        }
        cutSpeechForRouteChange()
        do {
            try buildSessionEngine()
            debugLog("[VoiceConv] engine config change: rewired")
        } catch {
            debugLog("[VoiceConv] engine config change: rebuild failed — \(error.localizedDescription)", level: .error)
            controller.permissionError = String(localized: "Couldn't restart the mic: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
            controller.stop()
        }
    }

    /// The reply or coach line playing when the route changed is ended, not
    /// resumed: a reply's unspoken rest is dropped (the chat keeps the full
    /// text) and listening reopens; a coach line ends as a finished one would.
    @MainActor
    private func cutSpeechForRouteChange() {
        switch controller.state {
        case .speaking:
            debugLog("[VoiceConv] reply cut by route change (\(unspokenReplyCharacters()) chars unspoken)", level: .warning)
            controller.stopAnyOngoingSpeech()
        case .triggerSpeaking:
            debugLog("[VoiceConv] coach line cut by route change", level: .warning)
            controller.stopSynthesizer()
            controller.finishTriggerSpeech()
        default:
            break
        }
    }

    /// Characters of the reply being spoken that had not yet been handed to
    /// speech.
    @MainActor
    private func unspokenReplyCharacters() -> Int {
        let turns = controller.assistantViewModel.turns
        guard let index = controller.activeAssistantIndex, turns.indices.contains(index) else { return 0 }
        return max(0, turns[index].text.count - controller.spokenCharCursor)
    }

}

// MARK: - File-scope helpers
//
// Kept outside VoiceConversationController: each names no member of the
// type and calls nothing inside it, so none needs to be a member.
// `private` at file scope is fileprivate, so every call site in this
// file resolves the same way.

/// Defensive re-activation of the audio session
/// before we touch any AVAudioEngine node. The session
/// can drop into an inactive state between voice start and an engine
/// rebuild — AirPods interruption, a workout cue's coordinator handoff,
/// or a route change. AVFAudio
/// then throws an uncatchable Obj-C `NSInternalInconsistency`
/// when start() is called against an inactive session. Bail
/// with a Swift-catchable error here instead of letting the
/// app crash.
///
/// setActive fails for a handful of typical reasons: another app holds
/// the session, a system alarm is active, or a focus-mode override.
/// Surface it as a recoverable error; the caller catches and shows
/// `controller.permissionError` to the user.
private func activateAudioSessionForListening() throws {
    do {
        try AVAudioSession.sharedInstance().setActive(true, options: [])
    } catch {
        debugLog("[VoiceConv] setActive(true) failed before engine start: \(error.localizedDescription)", level: .warning)
        throw VoiceConversationController.VoiceError.audioSessionUnavailable(reason: error.localizedDescription)
    }
}

/// Voice processing (echo cancellation) on the input node, with other apps'
/// audio ducked as little as the system allows (`.min`, iOS 17+), so a
/// podcast keeps playing under the conversation. Only while the engine is
/// stopped (`AVAudioIONode.h`). A failure is logged and the session goes on
/// without it.
///
/// `setVoiceProcessingEnabled` is documented as throwing (Swift catches
/// NSError) but has been observed to raise NSException on stale state (e.g.
/// just after a session route change). The shim catches both.
@discardableResult
private func setVoiceProcessing(on input: AVAudioInputNode, enabled: Bool) -> Bool {
    var vpErr: NSError?
    guard FRSafeSetVoiceProcessing(input, enabled, &vpErr) else {
        debugLog("[VoiceConv] setVoiceProcessingEnabled(\(enabled)) failed: \(vpErr?.localizedDescription ?? "?")", level: .warning)
        return false
    }
    debugLog("[VoiceConv] voice processing \(enabled ? "enabled" : "disabled")")
    guard enabled else { return true }
    input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
        enableAdvancedDucking: false, duckingLevel: .min
    )
    return true
}

/// The input node's format, read AFTER voice processing is set: switching it
/// changes the bus format, and a tap installed with a stale format raises an
/// Obj-C exception. A zero rate or channel count (another app holding the
/// mic) fails loud here rather than crash in installTap.
private func usableInputFormat(of input: AVAudioInputNode) throws -> AVAudioFormat {
    let format = input.outputFormat(forBus: 0)
    debugLog("[VoiceConv] input format after reset+vp: sampleRate=\(format.sampleRate), channels=\(format.channelCount)")
    guard format.sampleRate > 0, format.channelCount > 0 else {
        throw VoiceConversationController.VoiceError.audioInputUnusable(
            sampleRate: format.sampleRate,
            channelCount: Int(format.channelCount)
        )
    }
    return format
}
