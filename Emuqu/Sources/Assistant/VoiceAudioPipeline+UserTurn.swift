// A user turn from start to final text: the listening watchdogs that decide it
// is over (silence, max length, stalled recognizer), the Apple final-result or
// WhisperKit transcription, and the empty-transcript retries.

import AudioToolbox
import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

extension VoiceAudioPipeline {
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
    /// on a live mic (`isSilentTurnOnLiveMic`): that turn is left to the
    /// recognizer, whose task ends on its own after a stretch of silence and
    /// is replaced (`handleTaskEnded`), instead of being finalised empty every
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

    /// The first-partial watchdog, which restarts the recognition task
    /// rather than committing a turn: if the recogniser has received NO
    /// partials in `controller.firstPartialTimeoutSec` AND we're hearing voice-like audio
    /// (sustained RMS > floor), it's probably hung. Restart once — capped so a
    /// genuinely busted recogniser can't ping-pong.
    @MainActor
    private func restartedStalledRecognizer() -> Bool {
        guard let started = controller.turnStartedAt, controller.lastTranscriptGrowthAt == nil,
              controller.firstPartialRestartsThisTurn == 0,
              Date().timeIntervalSince(started) >= controller.firstPartialTimeoutSec,
              controller.totalVoiceSecondsThisTurn >= 2.0 else { return false }
        controller.firstPartialRestartsThisTurn += 1
        debugLog("[VoiceConv] first-partial watchdog: no partials after \(Int(controller.firstPartialTimeoutSec))s despite \(String(format: "%.1f", controller.totalVoiceSecondsThisTurn))s voice — restarting recognition task", level: .warning)
        startFreshRecognitionTask()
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

    /// The turn stays `.listening` while its final text is produced (the
    /// Apple recognizer's final result, or WhisperKit's transcription);
    /// clearing `turnStartedAt` marks it as handed over, so a second finalize
    /// (a tap, push-to-talk) meanwhile is ignored instead of starting another
    /// one. The re-arm paths stamp a new turn start.
    @MainActor
    func finalizeUserTurn() {
        guard controller.state == .listening else {
            debugLog("[VoiceConv] finalizeUserTurn ignored — state=\(controller.state), not listening")
            return
        }
        controller.silenceTimer?.invalidate()
        controller.silenceTimer = nil
        guard controller.turnStartedAt != nil else {
            debugLog("[VoiceConv] finalizeUserTurn ignored — this turn is already being transcribed")
            return
        }
        controller.turnStartedAt = nil
        let bridge = controller.services.whisperKitSTTBridge
        guard controller.useWhisperKitForCurrentSession, bridge.modelReady else { return finalizeWithAppleFinal() }
        transcribeTurn(source: .whisperKit) { try await bridge.transcribeAndReset() }
    }

    /// The current task already ended with the turn's final text
    /// (`handleTaskEnded`): nothing is left to wait for on the Apple path;
    /// WhisperKit still transcribes its own audio.
    @MainActor
    func finalizeEndedTask() {
        guard controller.useWhisperKitForCurrentSession, controller.services.whisperKitSTTBridge.modelReady else {
            controller.silenceTimer?.invalidate()
            controller.silenceTimer = nil
            controller.turnStartedAt = nil
            completeFinalizeUserTurn()
            return
        }
        finalizeUserTurn()
    }

    /// Apple path: ends the task's audio and sends the recognizer's final
    /// result once it arrives (`beginAppleFinalWait`). A wait the final result
    /// does not reach within `SpeechFinalResultPolicy.finalResultTimeout`
    /// sends the partial, as a turn did before the final was waited for, and
    /// ends the wait (`endAppleFinalWait`), so the old task's late callbacks
    /// are dropped rather than written over the next turn.
    @MainActor
    private func finalizeWithAppleFinal() {
        guard let latch = beginAppleFinalWait() else { return completeFinalizeUserTurn() }
        let bound = SpeechFinalResultPolicy.finalResultTimeout
        transcribeTurn(source: .appleFinal) { [weak controller] in
            guard let final = await latch.wait(bound: bound) else {
                debugLog("[VoiceConv] final result not delivered within \(bound) s — sending the partial", level: .warning)
                controller?.audio.endAppleFinalWait(latch)
                return ""
            }
            return final
        }
    }

    /// Ends the wait `latch` belongs to, when it is still the current one.
    @MainActor
    func endAppleFinalWait(_ latch: RecognitionResultLatch) {
        guard controller.finalResultLatch === latch else { return }
        controller.finalizingGeneration = nil
        controller.finalResultLatch = nil
    }

    /// Ends the current task's audio (`endAudio()`) and routes its remaining
    /// callbacks to the returned latch (`applyRecognition`). The request is
    /// let go first, so a mic buffer arriving after the end is not appended.
    /// Nil when no request is running, so there is no final to wait for.
    @MainActor
    func beginAppleFinalWait() -> RecognitionResultLatch? {
        guard let request = controller.recognitionRequest else { return nil }
        let latch = RecognitionResultLatch()
        controller.finalizingGeneration = controller.recognitionTaskGeneration
        controller.finalResultLatch = latch
        controller.recognitionRequest = nil
        request.endAudio()
        return latch
    }

    /// Produces the text of the turn just finalized.
    typealias TurnTranscriber = @MainActor @Sendable () async throws -> String

    /// Where a finalized turn's text comes from, for the log.
    enum TurnTranscriptSource: String {
        case appleFinal = "Apple final result"
        case whisperKit = "WhisperKit"
    }

    /// Runs the turn's transcription as the controller's `transcriptionTask`,
    /// stamped with the turn's generation, so `stop()` cancels it and a result
    /// that outlives its turn is dropped.
    @MainActor
    func transcribeTurn(source: TurnTranscriptSource, with transcribe: @escaping TurnTranscriber) {
        let turn = controller.userTurnGeneration
        controller.transcriptionTask?.cancel()
        controller.transcriptionTask = Task { @MainActor [weak controller] in
            await controller?.audio.finalizeTurnWithTranscriber(transcribe, source: source, turn: turn)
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

    /// Awaits the turn's final text before running the rest of the finalize
    /// flow: the Apple recognizer's final result, or WhisperKit's
    /// transcription when the user picked it and its model is ready.
    /// `controller.partialTranscript` is overwritten with it so the
    /// downstream "send to AI" logic sees the same shape whichever produced
    /// the text. Empty text, or a WhisperKit throw, falls through to the
    /// partial Apple's recognizer captured, so voice mode never goes dark.
    ///
    /// Nothing is written or sent unless the turn is still the current one
    /// once the transcription returns: the user may have ended voice (and
    /// started it again) meanwhile.
    @MainActor
    private func finalizeTurnWithTranscriber(_ transcribe: TurnTranscriber, source: TurnTranscriptSource, turn: Int) async {
        guard isCurrentTurn(turn) else { return }
        var text = ""
        do {
            text = try await transcribe()
        } catch {
            debugLog("[VoiceConv] \(source.rawValue) transcribe failed: \(error.localizedDescription), using the Apple partial", level: .warning)
        }
        guard isCurrentTurn(turn) else {
            debugLog("[VoiceConv] \(source.rawValue) transcript dropped: its turn ended while it ran")
            return
        }
        controller.transcriptionTask = nil
        debugLog("[VoiceConv] \(source.rawValue) transcript: \(text.count) chars")
        if !text.isEmpty { controller.partialTranscript = text }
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
        // With no request left (`beginAppleFinalWait`) a fresh task starts too.
        if micIsAlive || controller.recognitionRequest == nil { startFreshRecognitionTask() }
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
}

extension VoiceAudioPipeline {
    /// A new user turn on the session's running engine: fresh accumulators,
    /// a fresh recognition request, the silence timer, `.listening`. The
    /// engine is not restarted per turn while echo cancellation runs; it is
    /// built at the session's first turn, again when a configuration change
    /// or a failed rebuild left it stopped (`ensureSessionEngine`), and at
    /// every turn without echo cancellation (`stopEngineForRebuild`).
    @MainActor
    func beginUserTurn() {
        resetTurnAccumulators()
        if !controller.echoCancelled { stopEngineForRebuild() }
        guard ensureSessionEngine() else { return }
        startFreshRecognitionTask()
        armSilenceTimer()
        controller.state = .listening
    }

    /// Everything a new turn has to forget: VAD voice + silence accumulators,
    /// the transcript-growth tracker behind the stalled-transcript backup, the
    /// turn-start stamp for the 30 s max-duration watchdog, the turn
    /// generation that late results from earlier turns are checked against
    /// (`userTurnGeneration`), and the empty-
    /// re-arm counter (capped across CONSECUTIVE empties, not lifetime, so a
    /// new user-driven turn always gets the full retry budget).
    @MainActor
    private func resetTurnAccumulators() {
        controller.partialTranscript = ""
        controller.lastVoiceDetectedAt = nil
        controller.totalVoiceSecondsThisTurn = 0
        controller.lastTranscriptGrowthAt = nil
        controller.lastTranscriptLength = 0
        controller.turnStartedAt = Date()
        controller.userTurnGeneration += 1
        controller.firstPartialRestartsThisTurn = 0
        controller.consecutiveEmptyReArms = 0
    }
}
