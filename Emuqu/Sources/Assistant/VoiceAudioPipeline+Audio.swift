import AudioToolbox
import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

// The capture side's turn handling on `VoiceAudioPipeline`: the voice-chat
// start cue, audio-session interruption recovery and teardown, the silence
// timer that ends a user turn, finalising and dispatching the transcript, and
// observing the assistant's stream so its reply is spoken. TTS, permissions,
// the system prompt and the synthesizer delegate live in
// `VoiceConversationController+Speech.swift`.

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
    static func announceVoiceChatStart() {
        // Light haptic: "impact soft" is meant for exactly this kind
        // of subtle UI confirmation.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
    /// `BackgroundAudioManager.beginCue()` keeps it without a category gap.
    /// The deactivation then goes through the cue manager's transition queue
    /// (`deactivateIfIdle`), which leaves the session up while a cue plays or
    /// another claimant holds it: deactivating would cut the cue off
    /// mid-sentence. `endCue(_:)` deactivates the session once it finishes.
    @MainActor
    func teardownAudioPipeline() {
        controller.silenceTimer?.invalidate()
        controller.silenceTimer = nil
        controller.recognitionTask?.cancel()
        controller.recognitionTask = nil
        controller.recognitionRequest?.endAudio()
        controller.recognitionRequest = nil
        stopAudioEngineSafely()
        controller.services.audioSessionCoordinator.release(.voice)
        deactivateAudioSession(isRetry: false)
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
    ///
    /// Not `try?`, which would swallow
    /// every error. The genuinely benign case (deactivating an already-
    /// inactive session) is one specific OSStatus; everything else means
    /// the session is wedged active, which permanently blocks the mic on
    /// the next voice turn. So a failed first attempt is logged and retried
    /// after a brief delay, and if the retry fails too, the user-visible
    /// permission error surfaces so they get a tap-to-recover instead of
    /// silent breakage.
    @MainActor
    private func deactivateAudioSession(isRetry: Bool) {
        let owner = controller
        controller.services.backgroundAudioManager.deactivateIfIdle { error in
            Self.deactivationFinished(error, owner: owner, isRetry: isRetry)
        }
    }

    /// Runs on the cue manager's queue. A failure other than "already
    /// inactive" goes back to the main actor for the retry or the error.
    nonisolated private static func deactivationFinished(
        _ error: Error?, owner: VoiceConversationController, isRetry: Bool
    ) {
        guard let error, !isAlreadyInactive(error as NSError) else {
            if isRetry { debugLog("[VoiceConv] AVAudioSession deactivate succeeded on retry") }
            return
        }
        let description = error.localizedDescription
        Task { @MainActor in
            owner.audio.handleDeactivationFailure(description, isRetry: isRetry)
        }
    }

    /// 560030580 == kAudioSessionNotActiveError: the session was already inactive.
    nonisolated private static func isAlreadyInactive(_ error: NSError) -> Bool {
        error.domain == NSOSStatusErrorDomain && error.code == 560030580
    }

    /// The first failure schedules the second and last attempt; a failed
    /// retry is user-visible on purpose.
    @MainActor
    private func handleDeactivationFailure(_ description: String, isRetry: Bool) {
        guard isRetry else {
            debugLog("[VoiceConv] AVAudioSession deactivate failed: \(description) — scheduling recovery", level: .warning)
            Task { @MainActor [weak controller] in
                await sleepQuietly(500_000_000, context: "deactivateAudioSession")
                controller?.audio.deactivateAudioSession(isRetry: true)
            }
            return
        }
        debugLog("[VoiceConv] AVAudioSession deactivate retry failed: \(description)", level: .error)
        controller.permissionError = String(localized: "Microphone is currently held by another app. Try again in a moment, or restart the app if it persists.", bundle: LanguageManager.appBundle)
    }

    func armSilenceTimer() {
        controller.silenceTimer?.invalidate()
        controller.silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak controller] _ in
            Task { @MainActor in controller?.audio.silenceTimerTick() }
        }
    }

    /// One 0.2 s tick of the listening/speaking watchdog. Barge-in while the
    /// AI speaks; everything else only applies while we're listening.
    @MainActor
    private func silenceTimerTick() {
        if controller.state == .speaking {
            controller.checkForBargeIn()
            return
        }
        guard controller.state == .listening else { return }
        if hitMaxTurnDuration() { return }
        if restartedStalledRecognizer() { return }
        commitTurnIfSettled()
    }

    /// Max-turn safety cap: the recognizer can stall silently in sustained
    /// noise. Force-finalize at 30 s — unless the user has simply been silent
    /// on a live mic (`isSilentTurnOnLiveMic`): that turn is left to the 45 s
    /// long-idle recognizer restart instead of being finalised empty every
    /// 30 s, which counted toward the empty-transcript give-up and ended voice
    /// after a few minutes of quiet. A dead mic (no buffers) still finalises,
    /// so its give-up still fires.
    @MainActor
    private func hitMaxTurnDuration() -> Bool {
        guard let started = controller.turnStartedAt, !isSilentTurnOnLiveMic(),
              Date().timeIntervalSince(started) >= controller.maxTurnDurationSec else { return false }
        debugLog("[VoiceConv] max-turn timeout (\(Int(controller.maxTurnDurationSec))s) — force-finalising")
        finalizeUserTurn()
        return true
    }

    /// The two recogniser watchdogs, both of which restart the recognition
    /// task rather than committing a turn.
    ///
    /// First-partial watchdog: if the recogniser has received NO
    /// partials in `controller.firstPartialTimeoutSec` AND we're hearing voice-like audio
    /// (sustained RMS > floor), it's probably hung. Restart once — capped so a
    /// genuinely busted recogniser can't ping-pong.
    ///
    /// Long-idle restart: SFSpeechRecognizer self-terminates after ~60 s of
    /// silence (undocumented but observable) and the next user utterance
    /// vanishes. If 45 s have passed with no partials and no active voice
    /// (user thinking?), pre-emptively restart. Not capped by the
    /// first-partial restart count: it guards a different failure.
    @MainActor
    private func restartedStalledRecognizer() -> Bool {
        guard let started = controller.turnStartedAt, controller.lastTranscriptGrowthAt == nil else { return false }
        let elapsed = Date().timeIntervalSince(started)
        if controller.firstPartialRestartsThisTurn == 0, elapsed >= controller.firstPartialTimeoutSec,
           controller.totalVoiceSecondsThisTurn >= 2.0 {
            controller.firstPartialRestartsThisTurn += 1
            debugLog("[VoiceConv] first-partial watchdog: no partials after \(Int(controller.firstPartialTimeoutSec))s despite \(String(format: "%.1f", controller.totalVoiceSecondsThisTurn))s voice — restarting recognition task", level: .warning)
            startFreshRecognitionTask()
            return true
        }
        guard controller.totalVoiceSecondsThisTurn < 0.5, elapsed >= controller.longIdleRestartSec else { return false }
        debugLog("[VoiceConv] long-idle (\(Int(controller.longIdleRestartSec))s) — pre-emptive recognition task restart", level: .warning)
        startFreshRecognitionTask()
        controller.turnStartedAt = Date() // reset the clock
        return true
    }

    /// The mic is delivering buffers but the user hasn't spoken this turn:
    /// under half a second of voice and no partial transcript.
    @MainActor
    private func isSilentTurnOnLiveMic() -> Bool {
        controller.buffersSinceTaskStart > 0 && controller.totalVoiceSecondsThisTurn < 0.5
            && controller.lastTranscriptGrowthAt == nil
    }

    /// The two end-of-turn triggers.
    ///
    /// Primary: RMS-VAD detected sustained voice and then silence.
    ///
    /// Backup: the transcript has substantive content and hasn't grown in
    /// `controller.stalledTranscriptCommitSec`. This catches the case where ambient noise
    /// keeps VAD alive but the recogniser has committed everything it heard.
    /// Without it, a user who pauses then says "how about now" ends up
    /// extending an existing partial transcript instead of starting a new turn.
    @MainActor
    private func commitTurnIfSettled() {
        if controller.totalVoiceSecondsThisTurn >= controller.minVoiceForTurnSec,
           let last = controller.lastVoiceDetectedAt,
           Date().timeIntervalSince(last) > controller.endOfTurnSilenceSec {
            debugLog("[VoiceConv] VAD silence trigger (\(String(format: "%.1f", controller.totalVoiceSecondsThisTurn))s voice, \(String(format: "%.1f", Date().timeIntervalSince(last)))s silence) — finalising")
            finalizeUserTurn()
            return
        }
        let trimmed = controller.partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= controller.stalledTranscriptMinChars,
              let lastGrowth = controller.lastTranscriptGrowthAt,
              Date().timeIntervalSince(lastGrowth) > controller.stalledTranscriptCommitSec else { return }
        debugLog("[VoiceConv] transcript stalled (\(trimmed.count) chars, no growth for \(String(format: "%.1f", Date().timeIntervalSince(lastGrowth)))s) — finalising")
        finalizeUserTurn()
    }

    /// On the WhisperKit path the turn stays `.listening` while it is
    /// transcribed; clearing `turnStartedAt` marks it as handed over, so a
    /// second finalize (a tap, push-to-talk) during the transcription is
    /// ignored instead of starting another one. The re-arm paths stamp a new
    /// turn start.
    @MainActor
    func finalizeUserTurn() {
        guard controller.state == .listening else {
            debugLog("[VoiceConv] finalizeUserTurn ignored — state=\(controller.state), not listening")
            return
        }
        controller.silenceTimer?.invalidate()
        controller.silenceTimer = nil
        guard controller.useWhisperKitForCurrentSession, controller.services.whisperKitSTTBridge.modelReady else {
            completeFinalizeUserTurn()
            return
        }
        guard controller.turnStartedAt != nil else {
            debugLog("[VoiceConv] finalizeUserTurn ignored — this turn is already being transcribed")
            return
        }
        controller.turnStartedAt = nil
        let bridge = controller.services.whisperKitSTTBridge
        transcribeTurn { try await bridge.transcribeAndReset() }
    }

    /// Produces the text of the turn just finalized.
    typealias TurnTranscriber = @MainActor @Sendable () async throws -> String

    /// Runs the turn's transcription as the controller's `transcriptionTask`,
    /// stamped with the turn's generation, so `stop()` cancels it and a result
    /// that outlives its turn is dropped.
    @MainActor
    func transcribeTurn(with transcribe: @escaping TurnTranscriber) {
        let turn = controller.userTurnGeneration
        controller.transcriptionTask?.cancel()
        controller.transcriptionTask = Task { @MainActor [weak controller] in
            await controller?.audio.finalizeUserTurnViaWhisperKit(transcribe, turn: turn)
        }
    }

    /// Ends the current turn for anything still awaiting on its behalf: the
    /// transcription is cancelled and the generation moves on, so a result
    /// already on its way is dropped (`isCurrentTurn`).
    @MainActor
    func endUserTurn() {
        controller.transcriptionTask?.cancel()
        controller.transcriptionTask = nil
        controller.userTurnGeneration += 1
    }

    /// WhisperKit path. When the user picked it as
    /// the STT provider AND its model is ready, await the
    /// per-turn transcription before running the rest of the
    /// finalize flow. Apple's `controller.partialTranscript` is overwritten with
    /// the WhisperKit result so the downstream "send to AI"
    /// logic sees the same shape regardless of which provider
    /// produced the text. If WhisperKit throws, we fall through to
    /// whatever Apple's recognizer captured, so voice mode never goes dark.
    ///
    /// Nothing is written or sent unless the turn is still the current one
    /// once the transcription returns: the user may have ended voice (and
    /// started it again) while Whisper ran.
    @MainActor
    private func finalizeUserTurnViaWhisperKit(_ transcribe: TurnTranscriber, turn: Int) async {
        guard isCurrentTurn(turn) else { return }
        var whisperText = ""
        do {
            whisperText = try await transcribe()
        } catch {
            debugLog("[VoiceConv] WhisperKit transcribe failed: \(error.localizedDescription), using Apple fallback", level: .warning)
        }
        guard isCurrentTurn(turn) else {
            debugLog("[VoiceConv] WhisperKit transcript dropped: its turn ended while it ran")
            return
        }
        controller.transcriptionTask = nil
        debugLog("[VoiceConv] WhisperKit transcript: \(whisperText.count) chars")
        if !whisperText.isEmpty { controller.partialTranscript = whisperText }
        completeFinalizeUserTurn()
    }

    /// The turn `turn` is still the one being listened to: not cancelled, no
    /// later turn or stop since it started, and the conversation listening.
    @MainActor
    private func isCurrentTurn(_ turn: Int) -> Bool {
        !Task.isCancelled && turn == controller.userTurnGeneration && controller.state == .listening
    }

    /// VAD said the user spoke but the recogniser produced no text.
    ///
    /// Tail of `finalizeUserTurn()` — a separate method so the
    /// WhisperKit-await branch can re-enter the same logic after the async
    /// transcribe completes. Apple's path calls this directly; WhisperKit's
    /// path awaits its bridge and then hops here.
    ///
    /// Two distinct failure modes, treated differently (conflating them
    /// kills voice too aggressively):
    ///
    ///   • Mic genuinely dead: buffers == 0 (audio engine running but the tap
    ///     isn't delivering frames). Hard tear-down after 3 consecutive —
    ///     needs a full restart to fix. 3 rather than 2 tolerates one
    ///     more transient before nuking voice.
    ///   • Recognizer confused: buffers > 0 but transcript empty (mic IS
    ///     hearing audio, recognizer isn't classifying it as speech). Keep
    ///     re-arming, just rotate the recognition task. AirPods auto-pause,
    ///     ambient noise, or low-volume speech land here. Tearing down voice
    ///     for these is hostile — the user can speak again any second. Capped
    ///     at 6 so a runaway loop can't burn battery (or corrupt AVFAudio).
    @MainActor
    private func handleEmptyTranscript() {
        controller.consecutiveEmptyReArms += 1
        let micIsAlive = controller.buffersSinceTaskStart > 0
        if let message = emptyTranscriptGiveUpMessage(micIsAlive: micIsAlive) {
            controller.permissionError = message
            controller.stop()
            return
        }
        debugLog("[VoiceConv] empty transcript — re-arming listening (retry \(controller.consecutiveEmptyReArms), micAlive=\(micIsAlive), buffers=\(controller.buffersSinceTaskStart), peak=\(String(format: "%.4f", controller.peakRMSSinceTaskStart)))", level: .warning)
        controller.lastVoiceDetectedAt = nil
        controller.totalVoiceSecondsThisTurn = 0
        // Reset the turn clock so the watchdog doesn't immediately
        // re-fire the same 30s-elapsed condition.
        controller.turnStartedAt = Date()
        // When the mic is alive, rotate the recognition task so the
        // next utterance lands on a clean transcript instead of
        // accumulating partials in a confused one.
        if micIsAlive { startFreshRecognitionTask() }
        armSilenceTimer()
        controller.drainPendingTriggersIfIdle()
    }

    /// The user-facing message to stop voice with, or nil to keep re-arming.
    @MainActor
    private func emptyTranscriptGiveUpMessage(micIsAlive: Bool) -> String? {
        let peak = String(format: "%.4f", controller.peakRMSSinceTaskStart)
        if !micIsAlive, controller.consecutiveEmptyReArms >= 3 {
            debugLog("[VoiceConv] \(controller.consecutiveEmptyReArms) consecutive empty re-arms with NO buffers — mic appears dead, tearing down voice (peak=\(peak))", level: .error)
            return String(localized: "Couldn't hear you. Tap to try again — or check that AirPods aren't in another app.", bundle: LanguageManager.appBundle)
        }
        if micIsAlive, controller.consecutiveEmptyReArms >= 6 {
            debugLog("[VoiceConv] \(controller.consecutiveEmptyReArms) recognizer-confused re-arms (buffers=\(controller.buffersSinceTaskStart) peak=\(peak)) — tearing down voice as a safety stop", level: .error)
            return String(localized: "I'm not picking up what you're saying. Tap to try again.", bundle: LanguageManager.appBundle)
        }
        return nil
    }

    func completeFinalizeUserTurn() {
        let transcript = controller.partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        debugLog("[VoiceConv] finalizing turn, transcript=\(transcript.count) chars")
        guard !transcript.isEmpty else {
            handleEmptyTranscript()
            return
        }
        // Real transcript handed off — clear the empty-re-arm counter.
        controller.consecutiveEmptyReArms = 0
        guard !droppedAsEcho(transcript) else { return }
        dispatchTranscript(transcript)
    }

    /// Both echo guards. Returns true when the transcript was dropped as
    /// bleed-through of the AI's own speech and listening has been re-armed.
    ///
    /// Echo guard: if this transcript looks substantively like the AI's
    /// last response, treat it as speaker bleed-through and drop it.
    /// Even with the drain delay, a sentence-end can sneak through over
    /// AirPods; this is the second line of defence.
    ///
    /// The drop must not be silent: the user could speak, the guard
    /// would drop their input, and they'd see / hear NOTHING — they'd tap to
    /// talk again, get the same silent treatment, and start questioning the
    /// app. So it logs at `.warning` (so it surfaces in Troubleshooting →
    /// "Recent Problems") AND shows a short user-facing banner. If the guard
    /// is wrong, the user sees that and re-speaks.
    private func droppedAsEcho(_ transcript: String) -> Bool {
        let lastAssistant = controller.assistantViewModel.turns.last(where: { $0.role == .assistant })?.text ?? ""
        if VoiceEchoHeuristics.mustReachGuard(transcript, lastAssistantTurn: lastAssistant) { return false }
        if controller.looksLikeEcho(of: transcript), !answersHeardConfirmation(transcript) {
            debugLog("[VoiceConv] 🔁 echo-guard dropped a transcript of \(transcript.count) characters (looked like bleed-through of AI's last reply) — re-arming listening", level: .warning)
            controller.services.assistantInbox.flashTransientNotice(String(
                localized: "Voice input matched the AI's last reply — likely echo. Tap to retry.",
                bundle: LanguageManager.appBundle
            ))
            reArmListening()
            return true
        }
        guard isMedicalRefusalEcho(transcript) else { return false }
        debugLog("[VoiceConv] 🔁 medical-refusal echo trap — dropping a transcript of \(transcript.count) characters that re-triggers a refusal already on screen", level: .warning)
        reArmListening()
        return true
    }

    /// A plain yes or no to a confirmation question the user has heard to
    /// the end is their answer, not echo, even when the reply above the
    /// question used the same word.
    private func answersHeardConfirmation(_ transcript: String) -> Bool {
        guard let pending = controller.assistantViewModel.actionConfirmations.pending, pending.delivered else { return false }
        return VoiceEchoHeuristics.answersConfirmation(transcript, question: pending.question)
    }

    /// Medical-refusal echo trap. The canned AFib / arrhythmia
    /// refusal literally contains the words "AFib" and "arrhythmia" — the
    /// exact tokens MedicalQueryGuard matches. Because voice actually
    /// SPEAKS that refusal (speakCompletedTurn), a partial mic echo that
    /// the generic 0.6-overlap guard misses would re-fire the guard
    /// and replay the refusal — an audible loop on top of the visible one.
    /// If this transcript would itself re-trigger a refusal that's ALREADY
    /// the last thing on screen AND it shares ≥40% of its tokens with that
    /// refusal (i.e. it's a fragment of our own speech, not a freshly
    /// worded new question), it's the refusal's own echo.
    private func isMedicalRefusalEcho(_ transcript: String) -> Bool {
        guard case .refuse(let reply) = MedicalQueryGuard.evaluate(transcript),
              controller.assistantViewModel.turns.last(where: { $0.role == .assistant })?.text == reply
        else { return false }
        return controller.echoOverlapRatio(transcript: transcript, against: reply) >= 0.4
    }

    /// A crisis or emergency report that interrupted the reply: sent like a
    /// finished turn, so the guard answers it and the answer is spoken.
    func answerInterruptingFragment(_ fragment: String) {
        debugLog("[VoiceConv] barge-in fragment of \(fragment.count) characters reaches the guard", level: .warning)
        dispatchTranscript(fragment)
    }

    /// Hand the transcript to the shared chat view model. It appends a user
    /// turn, kicks off the streaming send, and the chat UI updates the
    /// moment the assistant turn starts filling in.
    ///
    /// `.dispatched` covers three cases: a complete answer appended without a
    /// stream (`spokeInstantTurn`), a stream that started (the speaking window
    /// opens), and a dispatch that stopped before streaming — the routed
    /// provider unavailable or awaiting consent (`handledUnstartedDispatch`).
    private func dispatchTranscript(_ transcript: String) {
        debugLog("[VoiceConv] handing to AssistantViewModel: provider=\(controller.services.providerRegistry.activeProvider.id.rawValue), available=\(controller.services.providerRegistry.activeProvider.isAvailable)")
        let turnsBefore = controller.assistantViewModel.turns.count
        let outcome = controller.assistantViewModel.send(text: transcript, fromVoice: true)
        debugLog("[VoiceConv] send outcome: \(outcome)")
        switch outcome {
        case .dispatched:
            if spokeInstantTurn(turnsBefore: turnsBefore) || handledUnstartedDispatch() { return }
        case .queued:
            handleQueuedSend()
            return
        case .rejectedEmpty, .rejectedNoProvider:
            handleRejectedSend(outcome)
            return
        case .requiresConsent(let provider):
            handleConsentRequired(provider)
            return
        }
        beginSpeakingWindow()
    }

    /// Canned/instant turns (MedicalQueryGuard AFib /
    /// arrhythmia refusal, DeterministicIntent $0 answers) append a
    /// COMPLETE assistant turn and return WITHOUT streaming, so
    /// `isStreaming` stays false and no `speakableTextCursor` is ever
    /// published for that turn. The streaming observer only speaks text up
    /// to that cursor, and the synthesizer's `didFinish` (the only thing that
    /// re-arms the mic) fires only for an utterance it was handed, so such a
    /// turn would go unspoken and leave voice in `.speaking`. Speak the
    /// finished turn directly; `didFinish` then re-arms listening.
    ///
    /// Recognised by what this send appended — exactly a user turn and a
    /// non-empty assistant turn — not by `isStreaming`: the medical guard
    /// answers even while another reply streams (a queued voice send), and a
    /// dispatch the consent gate stopped appends nothing, so the previous
    /// reply at the end of the list is not mistaken for this answer.
    private func spokeInstantTurn(turnsBefore: Int) -> Bool {
        let turns = controller.assistantViewModel.turns
        guard turns.count == turnsBefore + 2, let last = turns.last, last.role == .assistant,
              !last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        debugLog("[VoiceConv] dispatched a complete (non-streamed) turn — speaking it directly so voice doesn't wedge in .speaking")
        speakCompletedTurn(last.text)
        speakConfirmationQuestion(under: turns.count - 1)
        return true
    }

    /// `send` returned `.dispatched` but no stream started and no answer was
    /// appended: the routed provider was unavailable (its error is set) or
    /// lacks consent (the request is held for the consent sheet). Handled like
    /// the matching rejected outcome, instead of opening a speaking window
    /// that no stream would ever close.
    private func handledUnstartedDispatch() -> Bool {
        guard !controller.assistantViewModel.isStreaming else { return false }
        if let pending = controller.assistantViewModel.pendingConsentRequest {
            handleConsentRequired(pending.provider)
        } else {
            handleRejectedSend(.rejectedNoProvider)
        }
        return true
    }

    /// The previous AI turn was still streaming; the view-model queued this
    /// transcript and will dispatch on finishStream.
    ///
    /// Merely re-arming listening and hoping the
    /// user would speak again is not enough: if they didn't, the queued turn would dispatch
    /// silently (text in chat, no TTS) and to the user it would look like
    /// the message never sent, because no spoken reply comes. So we eagerly
    /// subscribe to `$isStreaming` so the moment our queued send fires
    /// (isStreaming flips false → true after the in-flight one finishes), we
    /// hook up TTS observation for the new turn. The user's message IS
    /// accepted; this just connects the voice loop to the eventual response.
    ///
    /// The observer waits for the next "stream started" edge AFTER this
    /// point: we see isStreaming = true RIGHT NOW (the in-flight one), then
    /// false when it finishes, then true again when our queued send fires.
    private func handleQueuedSend() {
        debugLog("[VoiceConv] send queued behind in-flight stream — wiring deferred TTS observation, also re-arming listening")
        controller.partialTranscript = ""
        controller.lastVoiceDetectedAt = nil
        controller.totalVoiceSecondsThisTurn = 0
        wireQueuedTurnObserver()
        startFreshRecognitionTask()
        armSilenceTimer()
        controller.state = .listening
    }

    /// An empty transcript just re-arms. A real drop — no provider can take
    /// the turn (no key, or Flo switched off) — surfaces the view model's own
    /// error, which says which.
    private func handleRejectedSend(_ outcome: AssistantViewModel.SendOutcome) {
        if case .rejectedEmpty = outcome {
            reArmListening()
            return
        }
        let detail = controller.assistantViewModel.errorMessage
            ?? String(localized: "Voice can't send right now.", bundle: LanguageManager.appBundle)
        debugLog("[VoiceConv] ❌ send dropped: \(detail)", level: .warning)
        controller.permissionError = detail
        reArmListening()
    }

    /// Voice can't surface a sheet — the chat view owns the consent
    /// presentation. The view model holds the question as the pending
    /// consent request; tell the user to open the Flo tab, where accepting
    /// the per-provider data-sharing notice sends it. Voice stops, so the
    /// answer appears in the chat rather than being spoken.
    private func handleConsentRequired(_ provider: ProviderID) {
        debugLog("[VoiceConv] send blocked on per-provider consent for \(provider.rawValue) — surfacing UI hint and stopping voice", level: .warning)
        controller.permissionError = String(localized: "Open the Flo tab to accept the data-sharing notice for \(provider.displayName). Your question is sent when you accept, and the answer appears in the chat.", bundle: LanguageManager.appBundle)
        controller.partialTranscript = ""
        controller.lastVoiceDetectedAt = nil
        controller.totalVoiceSecondsThisTurn = 0
        controller.stop()
    }

    /// Clear this turn's transcript + VAD accumulators and go back to
    /// listening on a fresh recognition task. A trigger queued while the
    /// user was mid-sentence plays now: the turn was dropped (empty or
    /// echo), so no reply is coming whose end would drain the queue.
    private func reArmListening() {
        controller.partialTranscript = ""
        controller.lastVoiceDetectedAt = nil
        controller.totalVoiceSecondsThisTurn = 0
        controller.turnStartedAt = Date()
        startFreshRecognitionTask()
        armSilenceTimer()
        controller.state = .listening
        controller.drainPendingTriggersIfIdle()
    }

    /// Don't suspend the mic — keep it running so the user can interrupt
    /// by speaking ("hands-free barge-in"). Triggers go through
    /// controller.checkForBargeIn() which has stricter gates than the normal turn-
    /// commit path so passing noise / TTS tails don't false-positive.
    ///
    /// `controller.ttsStartedAt` is cleared here; the synthesizer delegate sets it when
    /// audio actually begins playing. Until then barge-in is gated off (it
    /// also checks `controller.synthesizer.isSpeaking`) so ambient noise during the
    /// "thinking" pause can't cancel the response. The barge-in baselines
    /// reset for the same reason — only speech arriving AFTER the AI starts
    /// counts, not leftovers from listening state.
    private func beginSpeakingWindow() {
        controller.partialTranscript = ""
        // Track the assistant turn dispatch() reserved as the LAST element.
        controller.activeAssistantIndex = controller.assistantViewModel.turns.indices.last
        controller.spokenCharCursor = 0
        controller.currentResponseText = ""
        controller.textChunker.reset()
        controller.ttsStartedAt = nil
        controller.bargeInBaselineLength = controller.partialTranscript.count
        controller.bargeInBaselineWordCount = VoiceConversationController.wordCount(controller.partialTranscript)
        controller.lastSubBargeInRMSAt = Date()
        startFreshRecognitionTask()
        // Re-arm the timer so controller.checkForBargeIn() ticks during .speaking.
        armSilenceTimer()
        controller.state = .speaking
        // Subscribe to the view model's published state so we mirror the
        // assistant's growing turn into TTS as it streams.
        observeAssistantStreaming()
    }

    // MARK: - Assistant streaming observation
    //
    // Voice doesn't run its own LLM; it observes the shared AssistantViewModel
    // and mirrors the streaming assistant turn into TTS as new tokens arrive.

    /// When a voice send returns `.queued` (because a
    /// previous AI stream was still in flight), the queued turn will
    /// dispatch later. We need to detect that exact moment so we can
    /// hook up TTS observation for the assistant turn that's about to
    /// stream. Watches `$isStreaming` for the next false → true edge
    /// AFTER the current in-flight stream ends, then sets up the
    /// usual streaming observation. One-shot — auto-cancels after the
    /// transition fires.
    ///
    /// Only a stream that started AFTER this point counts: the one running now
    /// is the stream we queued behind. The view model finishes it and drains
    /// our queued send in one main-actor run, so the observation loop delivers
    /// `isStreaming == true` once for both writes; the stream generation is
    /// what tells the two streams apart (`VoiceTurnPolicy.queuedTurnStarted`).
    @MainActor
    func wireQueuedTurnObserver() {
        // Bump the speak generation so any in-flight observation
        // callbacks from the previous turn no-op when their values land.
        controller.responseSpeakGeneration += 1
        let myGeneration = controller.responseSpeakGeneration
        let wired = Self.streamEdge(of: controller)
        let handle = ObservationLoop.observe(controller, read: Self.streamEdge, onChange: { controller, now in
            // Ignore late-arriving values from a previous wiring.
            guard controller.responseSpeakGeneration == myGeneration,
                  VoiceTurnPolicy.queuedTurnStarted(wiredTo: wired, now: now) else { return }
            controller.audio.beginQueuedTurnSpeaking()
        })
        controller.assistantObservers.append(handle)
    }

    private static func streamEdge(of controller: VoiceConversationController) -> VoiceTurnPolicy.StreamEdge {
        VoiceTurnPolicy.StreamEdge(
            isStreaming: controller.assistantViewModel.isStreaming,
            generation: controller.assistantViewModel.streamGeneration)
    }

    /// Our queued send just started streaming — reset the speaking-window
    /// state and wire TTS observation to the new assistant turn.
    @MainActor
    private func beginQueuedTurnSpeaking() {
        controller.activeAssistantIndex = controller.assistantViewModel.turns.indices.last
        controller.spokenCharCursor = 0
        controller.currentResponseText = ""
        controller.textChunker.reset()
        controller.ttsStartedAt = nil
        controller.bargeInBaselineLength = controller.partialTranscript.count
        controller.bargeInBaselineWordCount = VoiceConversationController.wordCount(controller.partialTranscript)
        controller.lastSubBargeInRMSAt = Date()
        controller.state = .speaking
        observeAssistantStreaming()
        debugLog("[VoiceConv] queued turn dispatched — TTS observation now wired (assistantIdx=\(controller.activeAssistantIndex ?? -1))")
    }

    /// Drops any prior observation before opening a fresh pair, and bumps
    /// the speak-generation so in-flight callbacks from the
    /// previous response no-op when they finally fire.
    ///
    /// The `isStreaming` half watches for the AI finishing, so the remainder
    /// drains and the mic reopens for the user's follow-up.
    @MainActor
    func observeAssistantStreaming() {
        controller.cancelAssistantObservers()
        controller.responseSpeakGeneration += 1
        let myGeneration = controller.responseSpeakGeneration
        let speaking = ObservationLoop.observe(
            controller, initial: true,
            read: { ($0.assistantViewModel.turns, $0.assistantViewModel.speakableTextCursor) }
        , onChange: { controller, pair in
            guard controller.responseSpeakGeneration == myGeneration else { return }
            controller.audio.speakUpToCursor(turns: pair.0, cursors: pair.1)
        })
        let wired = Self.streamEdge(of: controller)
        let finishing = ObservationLoop.observe(controller, read: Self.streamEdge, onChange: { controller, now in
            guard controller.responseSpeakGeneration == myGeneration,
                  VoiceTurnPolicy.spokenResponseFinished(wiredTo: wired, now: now),
                  controller.state == .speaking else { return }
            controller.audio.finishResponseFromAssistant()
        })
        controller.assistantObservers.append(contentsOf: [speaking, finishing])
    }

    /// Watch the assistant's growing text and feed deltas to TTS at sentence
    /// boundaries — BUT only up to the speakable cursor published by the
    /// view model. Text past the cursor hasn't yet cleared the "will the
    /// model call a tool?" decision point and may still be rewound if a
    /// tool_use arrives. Speaking it prematurely causes the "Based on your
    /// data… oh wait" glitch the streaming rule prevents.
    ///
    /// If no cursor is published yet, treat it as 0 — we're mid-round and
    /// nothing has been marked safe.
    ///
    /// A cursor below what was already spoken means the view model rewound
    /// the text: a round's text spoken before a tool call was cut, or a
    /// failed reply was taken out for a fallback's answer. The spoken
    /// position follows it back, so the new text is spoken from its start
    /// instead of skipping its first characters, and the part of the
    /// withdrawn text still waiting in the chunker (an unfinished sentence)
    /// is dropped rather than spoken in front of it. What was already spoken
    /// stays spoken.
    @MainActor
    private func speakUpToCursor(turns: [ChatTurn], cursors: [UUID: Int]) {
        guard let idx = controller.activeAssistantIndex, idx >= 0, idx < turns.count else { return }
        let turn = turns[idx]
        guard turn.role == .assistant else { return }
        let safeLen = min(cursors[turn.id] ?? 0, turn.text.count)
        if safeLen < controller.spokenCharCursor {
            controller.textChunker.withdrawLast(controller.spokenCharCursor - safeLen)
            controller.spokenCharCursor = safeLen
        }
        guard safeLen > controller.spokenCharCursor else { return }
        let start = turn.text.index(turn.text.startIndex, offsetBy: controller.spokenCharCursor)
        let end = turn.text.index(turn.text.startIndex, offsetBy: safeLen)
        let delta = String(turn.text[start ..< end])
        controller.spokenCharCursor = safeLen
        controller.currentResponseText = String(turn.text.prefix(safeLen))
        if let chunk = controller.textChunker.append(delta: delta) { controller.speak(chunk, numbersVerified: true) }
    }

    @MainActor
    func finishResponseFromAssistant() {
        speakResponseTail()
        // Tear the subscriptions down — they'll re-arm next time the user
        // finalises a turn. Keeping them live would cause us to react to
        // typed turns the user makes from the chat input bar.
        // Bump the generation FIRST so any lingering observation callback
        // that was already in flight when finalize() ran no-ops
        // instead of pushing one more utterance after the response
        // is supposedly over.
        controller.responseSpeakGeneration += 1
        controller.cancelAssistantObservers()
        controller.activeAssistantIndex = nil
        controller.spokenCharCursor = 0
        // The synthesizer delegate re-arms listening when its queue drains.
        // With nothing queued (an empty round, or every chunk already played
        // while the stream was still open) no `didFinish` is coming, so
        // re-arm here.
        if controller.state == .speaking, !controller.synthesizer.isSpeaking, controller.llmTask == nil {
            controller.finishResponseSpeech()
        }
    }

    /// What is left to say when the reply ends: the unfinished last
    /// sentence, the app's confirmation question, or the recovery line when
    /// the reply failed with nothing said.
    @MainActor
    private func speakResponseTail() {
        if let remainder = controller.textChunker.finalize() { controller.speak(remainder, numbersVerified: true) }
        speakConfirmationQuestionIfShown()
        speakErrorRecoveryLineIfNeeded()
    }

    /// The app's own question for an action the assistant asked to take
    /// (`AssistantActionConfirmations.showPending`), spoken after the reply
    /// it was shown under. A voice user sees no chat bubble (the workout
    /// screens show none at all), and a "yes" may only answer a question the
    /// user was actually asked, in the app's exact wording rather than the
    /// model's. The question is already in the app language, so it is
    /// spoken as a scripted line in that language's voice. It joins
    /// `currentResponseText`, which the barge-in echo check compares the
    /// microphone against while it plays. The request can be confirmed only
    /// once this line has played to the end
    /// (`VoiceConversationController.confirmationLineEnded`); a reply voice
    /// detached from (a workout alert preempting it) never speaks it, so its
    /// request lapses. The question is spoken word for word or not at all
    /// (`speakVerbatim`): a line the output perimeter would rewrite is left
    /// unasked, so its request lapses too.
    @MainActor
    func speakConfirmationQuestionIfShown() {
        guard let idx = controller.activeAssistantIndex else { return }
        speakConfirmationQuestion(under: idx)
    }

    /// `speakConfirmationQuestionIfShown` for the turn at `idx`.
    @MainActor
    private func speakConfirmationQuestion(under idx: Int) {
        let turns = controller.assistantViewModel.turns
        guard turns.indices.contains(idx),
              turns[idx].role == .assistant, let question = turns[idx].confirmationPrompt,
              let line = controller.speakVerbatim(question, voice: WorkoutVoiceCoach.appLanguageVoice())
        else { return }
        controller.currentResponseText += (controller.currentResponseText.isEmpty ? "" : " ") + question
        controller.spokenConfirmation = (utterance: line, turnID: turns[idx].id)
    }

    /// What voice says when a reply fails. Without it the voice UI dies
    /// silently: the user speaks, hears nothing back, and has to look at the
    /// phone and tap the talk button again.
    ///
    /// With nothing said yet, a recovery line is spoken; its `didFinish`
    /// delegate then triggers `scheduleListenAfterAudioDrain` →
    /// `beginUserTurn`, so the mic is hot for the next question with no tap.
    /// A reply cut off partway gets a line saying so, queued after what was
    /// already said: otherwise the answer just stops mid-thought, which is
    /// how a walk heard Apple's rate limit. When Apple's model has paused the
    /// app (`AppleModelPause`), the line says until when; any other failure gets a generic
    /// line, and the chat banner keeps the real reason (auth, quota,
    /// network) until the user dismisses it or the next send clears it.
    @MainActor
    private func speakErrorRecoveryLineIfNeeded() {
        guard controller.assistantViewModel.errorMessage != nil else { return }
        let saidSomething = !controller.currentResponseText.isEmpty
        guard saidSomething || !controller.synthesizer.isSpeaking else { return }
        let bundle = LanguageManager.appBundle
        let reason = AppleModelPause.pausedUntil().map {
            String(localized: "Apple has paused its on-device model until \($0.formatted(date: .omitted, time: .shortened)). Ask again then.", bundle: bundle)
        } ?? String(localized: "Couldn't reach the AI. Try again.", bundle: bundle)
        let line = saidSomething ? String(localized: "I was cut off there.", bundle: bundle) + " " + reason : reason
        debugLog("[VoiceConv] AI stream errored \(saidSomething ? "after part of the reply" : "with no text emitted") — speaking the recovery line + auto re-arming listening", level: .warning)
        controller.speak(line, voice: WorkoutVoiceCoach.appLanguageVoice(), scripted: true, numbersVerified: true)
    }

    /// Speak a COMPLETE assistant turn that arrived without streaming
    /// (MedicalQueryGuard refusal, DeterministicIntent answer). Mirrors the
    /// speaking-window setup the streaming path runs at the tail of
    /// `completeFinalizeUserTurn`, but hands the whole text to the
    /// synthesizer in one utterance instead of feeding cursor-gated deltas.
    /// The synth's `didFinish` delegate re-arms the mic via
    /// `scheduleListenAfterAudioDrain`, so voice recovers exactly as it does
    /// after a streamed response — no wedged `.speaking` state.
    @MainActor
    func speakCompletedTurn(_ text: String) {
        // No LLM backs a canned turn; clear any stale task so the
        // `didFinish` re-arm guard (`controller.state == .speaking, controller.llmTask == nil`)
        // can fire.
        cancelLLM()
        controller.partialTranscript = ""
        controller.spokenCharCursor = 0
        controller.currentResponseText = text
        controller.textChunker.reset()
        // Synth delegate stamps controller.ttsStartedAt when audio actually begins;
        // until then barge-in is gated off.
        controller.ttsStartedAt = nil
        controller.bargeInBaselineLength = 0
        controller.bargeInBaselineWordCount = 0
        controller.lastSubBargeInRMSAt = Date()
        startFreshRecognitionTask()
        armSilenceTimer()
        controller.state = .speaking
        controller.speak(text)
    }

    func cancelLLM() {
        controller.llmTask?.cancel()
        controller.llmTask = nil
    }
}
