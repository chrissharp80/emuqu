// Sending a finished transcript to the conversation: the echo guards, each send
// outcome, re-arming the microphone, and opening the speaking window.

import AudioToolbox
import AVFoundation
import Combine
import Foundation
import Speech

extension VoiceAudioPipeline {
    /// Both echo guards, run only while the reply's audio is not taken out of
    /// the microphone signal (`controller.echoCancelled` false). Returns true
    /// when the transcript was dropped as bleed-through of the AI's own
    /// speech and listening has been re-armed.
    ///
    /// The drop is not silent: it logs at `.warning` (Troubleshooting →
    /// "Recent Problems") and shows a short banner, so a user whose words
    /// were dropped sees it and re-speaks.
    func droppedAsEcho(_ transcript: String) -> Bool {
        guard !controller.echoCancelled else { return false }
        let lastAssistant = controller.assistantViewModel.turns.last(where: { $0.role == .assistant })?.text ?? ""
        if VoiceEchoHeuristics.mustReachGuard(transcript, lastAssistantTurn: lastAssistant) { return false }
        if controller.looksLikeEcho(of: transcript), !answersHeardConfirmation(transcript) {
            debugLog("[VoiceConv] 🔁 echo-guard dropped a transcript of \(transcript.count) characters (no echo cancellation; looked like the AI's last reply) — re-arming listening", level: .warning)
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

    /// Medical-refusal echo trap. The canned AFib / arrhythmia refusal
    /// contains the exact tokens `MedicalQueryGuard` matches, and voice
    /// speaks it, so a partial echo the generic overlap guard misses would
    /// re-fire the guard and replay the refusal. A transcript that would
    /// re-trigger the refusal already last on screen AND shares at least 40%
    /// of its tokens with it is that refusal's own echo.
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
    func dispatchTranscript(_ transcript: String) {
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
    /// to that cursor, and the played-back report (the only thing that
    /// re-arms the mic) comes only for an utterance the speech output was
    /// handed, so such a turn would go unspoken and leave voice in
    /// `.speaking`. Speak the finished turn directly; its played-back report
    /// then re-arms listening.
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
        controller.turnStartedAt = Date()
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
    /// user was mid-sentence plays now: the turn was dropped (empty or not
    /// sendable), so no reply is coming whose end would drain the queue.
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
    /// `controller.ttsStartedAt` is cleared here; the speech output sets it when
    /// audio actually begins playing. Until then barge-in is gated off (it
    /// also checks `controller.speechOutput.hasUnplayedAudio`) so ambient noise during the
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
}
