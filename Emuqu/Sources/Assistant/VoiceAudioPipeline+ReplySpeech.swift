// Speaking the assistant's reply as it streams. Voice doesn't run its own LLM; it
// observes the shared AssistantViewModel and mirrors the streaming turn into TTS:
// sentence-boundary speech, the reply tail, confirmation questions and the error line.

import AudioToolbox
import AVFoundation
import Combine
import Foundation
import Speech

extension VoiceAudioPipeline {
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
        // The speech output re-arms listening once the last line has been
        // played back. With nothing left to play (an empty round, or every
        // chunk already played while the stream was still open) no such
        // report is coming, so re-arm here.
        if controller.state == .speaking, !controller.speechOutput.hasUnplayedAudio, controller.llmTask == nil {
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
    /// `currentResponseText`, the reply text barge-in reads a crisis
    /// fragment against while it plays. The request can be confirmed only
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
    func speakConfirmationQuestion(under idx: Int) {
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
    /// With nothing said yet, a recovery line is spoken; once it has been
    /// played back, `resumeListening` → `beginUserTurn` opens the mic for
    /// the next question with no tap.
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
        guard saidSomething || !controller.speechOutput.hasUnplayedAudio else { return }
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
    /// speech output in one utterance instead of feeding cursor-gated deltas.
    /// Its played-back report re-arms the mic via `resumeListening`, so voice
    /// recovers exactly as it does after a streamed response — no wedged
    /// `.speaking` state.
    @MainActor
    func speakCompletedTurn(_ text: String) {
        // No LLM backs a canned turn; clear any stale task so the
        // played-back re-arm guard (`controller.state == .speaking, controller.llmTask == nil`)
        // can fire.
        cancelLLM()
        controller.partialTranscript = ""
        controller.spokenCharCursor = 0
        controller.currentResponseText = text
        controller.textChunker.reset()
        // The speech output stamps controller.ttsStartedAt when audio actually
        // begins; until then barge-in is gated off.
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
