import AVFoundation
import Foundation
import Speech
import UIKit

// The public control surface: start / stop, interrupt, trigger
// handling and its queue. The state machine and settings stay in the main
// file; voice-activity detection lives in `+Pipeline.swift` and barge-in in
// `+Speech.swift`.

extension VoiceConversationController {
    // MARK: - Public control

    /// Toggle the conversation. Requests permissions on first use. A tap during
    /// a coach line with voice off starts voice once the line ends (`finishTriggerSpeech`).
    @MainActor
    func toggle() {
        debugLog("[VoiceConv] toggle() in state=\(state), partialTranscript.count=\(partialTranscript.count)")
        switch state {
        case .idle: Task { await start() }
        case .starting: break // already on the way — ignore extra taps
        case .listening: finalizeUserTurn()
        case .speaking: interrupt()
        case .triggerSpeaking: if (preemptedState ?? .idle) == .idle { preemptedState = .starting }
        }
    }

    /// Start the conversation. Requests mic + speech permissions, then opens
    /// the mic for the first user turn.
    ///
    /// Re-entrancy guard: `start()` is async with suspension points
    /// (permissions, audio activation). A second toggle while the first
    /// start() is suspended would interleave audio-engine setup —
    /// installTap on a half-configured engine throws an uncatchable
    /// Obj-C exception. State must be .idle
    /// for a fresh start; otherwise stop() and re-tap is the user path.
    ///
    /// It flips to `.starting` immediately so the UI shows "Connecting…"
    /// instead of "Tap to talk" during the permission/audio-warmup window.
    @MainActor
    func start() async {
        debugLog("[VoiceConv] start() entered, current state=\(state)")
        guard state == .idle else {
            debugLog("[VoiceConv] start() ignored — state=\(state) (not .idle); a session is already in flight", level: .warning)
            return
        }
        state = .starting
        permissionError = nil
        guard await ensurePermissions() else {
            debugLog("[VoiceConv] permissions failed", level: .warning)
            returnToIdleAfterFailedStart()
            return
        }
        guard state == .starting else { return } // ended while the permission prompts were up
        currentResponseText = ""
        partialTranscript = ""
        refreshLanguageForSession()
        pinSTTProviderForSession()
        // Re-arm the subsystem-identification preamble for this session.
        hasAnnouncedSubsystem = false
        openMicForFirstTurn()
    }

    /// Pin the STT provider for this session. The
    /// user can toggle the setting mid-conversation; doing so
    /// shouldn't mid-session-swap the recognizer (mixing Apple
    /// and WhisperKit transcripts is worse than either alone).
    /// Whatever they had selected at start() locks in until stop(). A
    /// WhisperKit preference falls back to Apple Speech when the app
    /// language isn't English (`STTProviderKind.effective`).
    ///
    /// When WhisperKit is the pick, kick off the model load early so it's
    /// likely ready by the time the user finishes their first utterance. The
    /// bridge is idempotent — safe to call repeatedly. With voice mode off
    /// nothing is loaded, so its model is never downloaded
    /// (`usesWhisperKit`).
    @MainActor
    private func pinSTTProviderForSession() {
        useWhisperKitForCurrentSession = Self.usesWhisperKit(
            preferred: services.settingsManager.settings.preferredSTTProvider,
            voiceModeOn: UserSettings.performanceFlag(.enableVoiceMode)
        )
        guard useWhisperKitForCurrentSession else { return }
        services.whisperKitSTTBridge.prepareModelIfNeeded()
        services.whisperKitSTTBridge.reset()
        debugLog("[VoiceConv] WhisperKit selected; preparing model")
    }

    /// Whether a voice session transcribes with WhisperKit, whose model is
    /// downloaded on first use: only with voice mode on and WhisperKit the
    /// effective pick (`STTProviderKind.effective`).
    static func usesWhisperKit(preferred: STTProviderKind, voiceModeOn: Bool) -> Bool {
        voiceModeOn && STTProviderKind.effective(preferred: preferred) == .whisperKit
    }

    /// NOTE: voice conversation does NOT use BackgroundAudioManager.
    /// Our own `.playAndRecord` session with a live mic tap keeps the app
    /// running in the background; BackgroundAudioManager only holds the
    /// session for the length of one spoken workout cue. All claims go
    /// through the `AudioSessionCoordinator`, which keeps `.playAndRecord`
    /// while voice holds its claim, so a cue never switches the category to
    /// `.playback` under the recogniser.
    ///
    /// `beginUserTurn()` handles `startAudioEngineAndRecognizer()` internally
    /// (it has to, for post-TTS mic re-unmute on speaker playback), so we
    /// don't call it separately — that would duplicate the engine start.
    ///
    /// The "mic is live" cue is a haptic + short "Tink" chime, matching the
    /// Siri-style start affordance. No TTS: the user is about to speak
    /// themselves and a spoken prompt would collide. It fires once
    /// `beginUserTurn()` has the recognizer listening, so the user starts
    /// talking into a live mic; a start that failed or was ended plays no
    /// chime. Coach triggers that arrived while voice was starting were
    /// queued (`handleTrigger`) and play once the mic is open.
    ///
    /// `configureAudioSessionForConversation` claims the session for voice
    /// before activating it, so a failed activation releases that claim:
    /// otherwise the coordinator would keep reporting voice as active and no
    /// cue or breathing teardown would deactivate the session.
    @MainActor
    private func openMicForFirstTurn() {
        do {
            try configureAudioSessionForConversation()
            installInterruptionObserver()
            Task { @MainActor in await openFirstTurn() }
            debugLog("[VoiceConv] started OK, opening the mic")
        } catch {
            debugLog("[VoiceConv] start failed: \(error.localizedDescription)", level: .error)
            services.audioSessionCoordinator.release(.voice)
            permissionError = String(localized: "Couldn't start the mic: \(error.localizedDescription)", bundle: LanguageManager.appBundle)
            returnToIdleAfterFailedStart()
        }
    }

    /// A start that never opened the mic: back to idle, and the triggers
    /// queued while it was starting play now (`handleTrigger`).
    @MainActor
    private func returnToIdleAfterFailedStart() {
        state = .idle
        drainPendingTriggersIfIdle()
    }

    /// The first user turn, then the start chime (only when it is
    /// listening), then any trigger queued while voice was starting.
    @MainActor
    private func openFirstTurn() async {
        await beginUserTurn()
        if state == .listening { VoiceAudioPipeline.announceVoiceChatStart() }
        drainPendingTriggersIfIdle()
    }

    /// Fully stop the conversation: cancel any LLM stream and any transcription
    /// still running for the last turn, stop TTS, close the mic, return to idle. The chat thread itself is preserved (the user's
    /// typed history doesn't get nuked just because they ended a voice
    /// session).
    ///
    /// Set the teardown flag FIRST so the re-entry
    /// through `assistantViewModel.cancel()` →
    /// `stopAnyOngoingSpeech()` doesn't try to auto-restart
    /// listening mid-teardown (that crashes installTap
    /// with an AVAudio format-mismatch).
    ///
    /// The chat's stream is cancelled only when it is voice's own
    /// (`cancelVoiceOwnedReply`): ending voice while a typed reply streams
    /// leaves that reply alone. Queued coach triggers are dropped: they were
    /// waiting on this conversation and must not play in the next one.
    @MainActor
    func stop() {
        isStoppingFully = true
        defer { isStoppingFully = false }
        cancelLLM()
        audio.endUserTurn()
        cancelVoiceOwnedReply()
        pendingTriggers.removeAll()
        cancelAssistantObservers()
        activeAssistantIndex = nil
        spokenCharCursor = 0
        stopSynthesizer()
        removeInterruptionObserver()
        teardownAudioPipeline()
        releaseSTT()
        state = .idle
        partialTranscript = ""
        currentResponseText = ""
        textChunker.reset()
        preemptedState = nil
    }

    /// Cancel the chat stream when voice owns it: voice is speaking a reply
    /// (`activeAssistantIndex` set) or a voice message is queued behind the
    /// stream. Otherwise only the speech stops (`stopAnyOngoingSpeech`, as
    /// `cancel()` would have done) and a typed reply keeps streaming.
    @MainActor
    private func cancelVoiceOwnedReply() {
        if activeAssistantIndex != nil || assistantViewModel.pendingSendOnFinish?.fromVoice == true {
            assistantViewModel.cancel()
        } else {
            stopAnyOngoingSpeech()
        }
    }

    /// Drop any pending WhisperKit buffers so a future
    /// session doesn't transcribe leftover audio. Resetting the
    /// session flag lets the next start() re-read the user's
    /// current preference.
    @MainActor
    private func releaseSTT() {
        if useWhisperKitForCurrentSession { services.whisperKitSTTBridge.reset() }
        useWhisperKitForCurrentSession = false
    }

    /// User tap (or detected speech) while the AI is speaking → kill the
    /// current response and open the mic for a new turn.
    ///
    /// Bump the speak-generation token BEFORE stopping
    /// the synthesizer. Otherwise the synthesizer keeps playing
    /// ("tap mic to interrupt button should also interrupt it")
    /// because observation callbacks already in flight push the next
    /// chunk into speak() AFTER stopSynthesizer() returns. Same
    /// race that stopAnyOngoingSpeech() defends against.
    /// Bumping the generation makes any in-flight callback no-op
    /// before it can re-queue an utterance.
    ///
    /// `assistantViewModel.cancel()` re-enters `stopAnyOngoingSpeech()`, which
    /// would schedule its own listening restart while the state is still
    /// `.speaking`; the teardown flag suppresses that, so this method's
    /// `beginUserTurn()` is the only restart and two engine restarts never
    /// race on the same engine.
    ///
    /// `fragment` is a crisis or emergency report that interrupted the reply
    /// (`checkForBargeIn`). It is handed to the guard and answered with the
    /// crisis or emergency reply instead of being dropped with the transcript,
    /// so the user is not left to say it twice.
    @MainActor
    func interrupt(answering fragment: String? = nil) {
        cancelLLM()
        isStoppingFully = true
        assistantViewModel.cancel()
        isStoppingFully = false
        cancelAssistantObservers()
        activeAssistantIndex = nil
        spokenCharCursor = 0
        responseSpeakGeneration += 1
        stopSynthesizer()
        currentResponseText = ""
        textChunker.reset()
        // Reset the partial transcript so the fresh turn starts clean rather
        // than inheriting the barge-in fragment that caused the interrupt.
        partialTranscript = ""
        if let fragment {
            audio.answerInterruptingFragment(fragment)
            return
        }
        Task { @MainActor in await beginUserTurn() }
    }

    /// Preempt whatever's happening to run a prompt through the AI and speak
    /// the response. Doesn't append to the ongoing conversation — this is for
    /// trigger-driven interjections that shouldn't pollute the user's chat
    /// history with system-generated turns.
    ///
    /// The prompt itself is typically produced by a trigger rule; the
    /// conversation's contextSnapshotProvider injects real workout facts so
    /// the model can phrase the line with data, not guesses.
    /// Same queue-when-busy semantics as
    /// `handleTrigger`. The AI's mid-response answer to the user
    /// always finishes before a coaching interjection plays.
    /// `fallback` is said instead when the AI can't be asked, fails, or says nothing (`CoachCueSpeech`).
    @MainActor
    func speakAIResponse(toPrompt prompt: String, fallback: String? = nil) {
        if shouldQueueTrigger(.routine) {
            queueTrigger(.aiPrompt(prompt, fallback: fallback))
            return
        }
        playAIPromptTriggerNow(prompt: prompt, fallback: fallback)
    }

    /// Queue while voice is starting (any urgency: the session's audio isn't
    /// set up yet, and preempting `.starting` would abandon the start), or,
    /// for a routine trigger, while the user or the AI is busy.
    @MainActor
    private func shouldQueueTrigger(_ urgency: TriggerUrgency) -> Bool {
        state == .starting || (urgency == .routine && isBusyWithUserResponse())
    }

    /// Queue a trigger behind the current activity. With voice idle the only
    /// thing to wait for is a typed reply streaming in the chat, and no voice
    /// event would drain the queue, so the end of that reply drains it.
    @MainActor
    private func queueTrigger(_ trigger: VoiceTriggerQueue.Trigger, isRouteLine: Bool = false) {
        let dropped = pendingTriggers.enqueue(trigger, isRouteLine: isRouteLine)
        if dropped > 0 {
            debugLog("[VoiceConv] dropped \(dropped) stale pending trigger(s) — queue cap=\(VoiceTriggerQueue.capacity)", level: .warning)
        }
        debugLog("[VoiceConv] trigger queued — voice starting or user/AI busy, will play after (queue=\(pendingTriggers.count))")
        if state == .idle { drainWhenTypedReplyEnds() }
    }

    /// One observation of the chat's `isStreaming` while voice is idle: when
    /// the typed reply finishes, it stops itself and plays the queue. Voice
    /// starting meanwhile cancels it with the other assistant observers, and
    /// its own loop drains the queue from then on.
    @MainActor
    private func drainWhenTypedReplyEnds() {
        guard assistantObservers.isEmpty else { return }
        let handle = ObservationLoop.observe(self, read: { $0.assistantViewModel.isStreaming }, onChange: { controller, streaming in
            guard !streaming, controller.state == .idle else { return }
            controller.cancelAssistantObservers()
            controller.drainPendingTriggersIfIdle()
        })
        assistantObservers.append(handle)
    }

    @MainActor
    func playAIPromptTriggerNow(prompt: String, fallback: String?) {
        preemptForTrigger()
        currentResponseText = ""
        textChunker.reset()
        startAIInterjectionStream(prompt: prompt, fallback: fallback)
    }

    /// Interjections fire automatically (workout voice
    /// coach: split announcements, HR-zone nudges, route cues), so
    /// there is no moment to present a consent sheet. A cloud
    /// provider without recorded data-sharing consent must simply
    /// not receive the live HR/pace/street-name context this path
    /// ships — this `provider.send` is a cloud call with no
    /// consent check anywhere upstream. We skip
    /// the interjection and restore the voice state instead; the
    /// user enables it by accepting the provider notice in the
    /// Assistant tab once. A skipped, failed or stalled one says its `fallback`.
    @MainActor
    func startAIInterjectionStream(prompt: String, fallback: String?) {
        coachCue.fallback = fallback
        let provider = services.providerRegistry.activeProvider
        guard InterjectionGate.maySend(
            to: provider.id, disclaimerAccepted: assistantViewModel.hasAcceptedDisclaimer, services: services
        ) else {
            finishInterjectionAfterError()
            return
        }
        let stream = sendInterjection(prompt, to: provider)
        ttsStartedAt = Date()
        llmTask?.cancel()
        llmTask = Task { [weak self] in await self?.consumeInterjection(stream) }
        coachCue.armFallbackDeadline { [weak self] in if self?.llmTask != nil { self?.finishInterjectionAfterError() } }
    }

    /// Single-turn message list: just the prompt, no conversation history.
    /// This is intentional — interjections shouldn't leak into the main chat.
    /// The prompt and the live context sent with it are what the line's
    /// numbers are checked against (`interjectionGroundingSources`).
    @MainActor
    private func sendInterjection(_ prompt: String, to provider: AIProvider) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let context = contextSnapshotProvider?() ?? ""
        interjectionGroundingSources = [prompt, context]
        return provider.send(
            messages: [ChatTurn(role: .user, text: prompt)],
            model: services.providerRegistry.activeModel,
            contextRendered: context,
            systemPrompt: buildSystemPrompt()
        )
    }

    /// Drain an interjection stream into TTS. Interjections don't use tools,
    /// so a `toolUse` event from a provider is ignored. A failure is never
    /// shown; a stream cancelled by whatever replaced it leaves the state.
    @MainActor
    private func consumeInterjection(_ stream: AsyncThrowingStream<AIStreamEvent, Error>) async {
        do {
            try await drainInterjection(stream)
        } catch {
            guard !Task.isCancelled else { return }
            finishInterjectionAfterError()
        }
    }

    @MainActor
    private func drainInterjection(_ stream: AsyncThrowingStream<AIStreamEvent, Error>) async throws {
        for try await event in stream {
            if Task.isCancelled { return }
            applyInterjectionEvent(event)
        }
        // A stream that closes without `.done` still ends the interjection.
        if !Task.isCancelled, llmTask != nil { finishInterjection() }
    }

    @MainActor
    private func applyInterjectionEvent(_ event: AIStreamEvent) {
        switch event {
        case let .textDelta(delta): ingestInterjectionDelta(delta)
        case .done: finishInterjection()
        case .toolUse, .usage, .serverToolResult: break
        }
    }

    @MainActor
    func ingestInterjectionDelta(_ delta: String) {
        currentResponseText += delta
        if let chunk = textChunker.append(delta: delta) {
            speakGroundedCoachLine(chunk)
        }
    }

    /// Speaks an interjection's sentences, less those that state a number
    /// its data does not hold (`groundedCoachLine`).
    @MainActor
    private func speakGroundedCoachLine(_ chunk: String) {
        let grounded = Self.groundedCoachLine(chunk, sources: interjectionGroundingSources)
        guard !grounded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        speak(grounded)
    }

    /// `line` without the sentences stating a number that `sources` (the
    /// interjection's prompt and live workout context) do not hold, read as
    /// a chat reply's numbers are (`ReplyNumberGrounding`). A coaching line
    /// is spoken as it streams and is not asked again, so such a sentence is
    /// left unsaid; a line left with nothing says its fallback.
    static func groundedCoachLine(_ line: String, sources: [String]) -> String {
        let ungrounded = ReplyNumberGrounding.ungrounded(in: line, sources: sources)
        guard !ungrounded.isEmpty else { return line }
        debugLog("[VoiceConv] coaching line: \(ungrounded.count) number(s) not in its data left unsaid", level: .warning)
        return ReplyNumberGrounding.sentences(of: line, withoutStating: ungrounded)
    }

    /// A reply that said nothing at all says its scripted fallback instead.
    @MainActor
    func finishInterjection() {
        if let remainder = textChunker.finalize() {
            speakGroundedCoachLine(remainder)
        }
        if let line = coachCue.takeFallback() { speak(line, voice: WorkoutVoiceCoach.appLanguageVoice(), scripted: true) }
        let spoken = Self.groundedCoachLine(currentResponseText, sources: interjectionGroundingSources).trimmingCharacters(in: .whitespacesAndNewlines)
        if !spoken.isEmpty { lastInterjectionText = CoachVoiceGuard.scrub(spoken).scrubbed }
        llmTask = nil
        // State transition handled by the synthesizer delegate when the final
        // utterance finishes (restores preemptedState). With nothing queued
        // (the model chose to say nothing, or the speech already finished
        // while the stream was still open) no delegate call is coming, and
        // the mic stayed shut until the next trigger.
        if state == .triggerSpeaking, !coachCue.isBusy { finishTriggerSpeech() }
    }

    /// A gate-denied, failed or stalled interjection (its stream is cancelled)
    /// says its fallback, if any; else the trigger ends as a finished line's would, once speech stops.
    @MainActor
    func finishInterjectionAfterError() {
        cancelLLM()
        if let line = coachCue.takeFallback() {
            speak(line, voice: WorkoutVoiceCoach.appLanguageVoice(), scripted: true)
        } else if !coachCue.isBusy {
            finishTriggerSpeech()
        }
    }

    /// Urgency tier for trigger dispatch. Routine = "respect the
    /// user's flow"; urgent = "interrupt anyway, this matters." The
    /// routine path queues when the user is mid-utterance or the AI
    /// is mid-response; the urgent path preempts unconditionally
    /// AFTER first saving the in-progress dictation to the
    /// clipboard so the user doesn't lose what they were saying.
    enum TriggerUrgency {
        case routine
        case urgent
    }

    /// Not a hard preempt (cancelLLM + stopSpeaking +
    /// state swap): that kills in-flight user responses, which the
    /// user perceives as "the chat session died." If the AI is
    /// busy, enqueue and play after the current response completes.
    /// Only fire immediately when the AI is idle.
    ///
    /// Urgency split:
    ///   • routine triggers (mile markers, drift cues, terrain
    ///     calls) — queue while the user is mid-utterance
    ///     (`isBusyWithUserResponse()`) or the AI is mid-response.
    ///   • urgent triggers (HR-spike alerts, threshold breaches,
    ///     strap-drop) — preempt regardless. Before
    ///     preempting, copy the in-progress `partialTranscript` to
    ///     the system clipboard with a 60 s expiration so the user
    ///     can paste their lost words back in once the alert is
    ///     handled. The clipboard write mirrors the security
    ///     pattern used elsewhere in the app
    ///     (.localOnly + expirationDate).
    ///
    /// Any trigger arriving while voice is starting waits for the mic to open
    /// (`shouldQueueTrigger`); the first turn drains it. A queued route line
    /// (`isRouteLine`) is replaced by a newer one and expires (`VoiceTriggerQueue`).
    @MainActor
    func handleTrigger(message: String, urgency: TriggerUrgency = .routine, isRouteLine: Bool = false) {
        if shouldQueueTrigger(urgency) {
            queueTrigger(.spokenLiteral(message), isRouteLine: isRouteLine)
            return
        }
        // Save the user's in-progress words BEFORE the urgent preempt
        // wipes `partialTranscript` (playSpokenTriggerNow clears it). User
        // can paste them back once they've heard the alert.
        if urgency == .urgent { saveInProgressWordsToClipboard(reason: "urgent alert preempting") }
        playSpokenTriggerNow(message: message)
    }

    /// Copy the live `partialTranscript` to the system clipboard so
    /// it survives an urgent preempt. No-op when there's nothing to
    /// save. 60-s expiration + `.localOnly` matches the per-message
    /// copy path elsewhere in the app — clipboard contents don't
    /// linger past the immediate paste-back window and never sync
    /// to other devices.
    @MainActor
    private func saveInProgressWordsToClipboard(reason: String) {
        let words = partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        // Honor `preserveClipboardForPaste` (default
        // true): an interrupting alert makes it easy to lose the thread, and a
        // 60 s expiration would throw away the dictated words.
        // When the toggle is on, the urgent-alert clipboard save
        // sticks until the user pastes it or copies something else;
        // when off, the 60 s security cap applies.
        // Routed through `PasteboardWriter`, which owns the `.localOnly` +
        // opt-out-expiry policy, so there is one copy of the rule across the
        // app's write sites.
        PasteboardWriter.copy(words, preserveForPaste: services.settingsManager.settings.preserveClipboardForPaste)
        debugLog("[VoiceConv] saved \(words.count)-char partialTranscript to clipboard (\(reason))")
    }

    /// True when an AI conversation turn is
    /// in flight (LLM streaming OR synthesizer mid-utterance from the
    /// AI's reply). The workout-coach uses this to decide whether to
    /// re-announce the speaker before its alert preempts the AI — so
    /// the user hears a clear handoff instead of one continuous voice.
    @MainActor
    var isAIInFlight: Bool {
        if llmTask != nil { return true }
        if assistantViewModel.isStreaming { return true }
        if synthesizer.isSpeaking, state == .speaking { return true }
        return false
    }

    @MainActor
    func playSpokenTriggerNow(message: String) {
        preemptForTrigger()
        speak(message, voice: WorkoutVoiceCoach.appLanguageVoice(), scripted: true)
    }

    /// Everything a trigger does before its line plays. Snapshots the
    /// pre-preemption state once (multiple triggers in quick succession keep
    /// the first snapshot). A reply voice was speaking is detached
    /// (`detachFromSpokenReply`), so its stream doesn't keep feeding speech
    /// during and after the alert. The recognition task is renewed only
    /// when the mic is live; with voice idle there is no engine to feed it.
    @MainActor
    private func preemptForTrigger() {
        if preemptedState == nil { preemptedState = state }
        if state == .speaking { detachFromSpokenReply() }
        let micIsLive = state != .idle && state != .starting
        cancelLLM()
        stopSynthesizer()
        silenceTimer?.invalidate()
        silenceTimer = nil
        if micIsLive { startFreshRecognitionTask() }
        partialTranscript = ""
        state = .triggerSpeaking
    }

    /// Stop speaking the chat reply in progress: in-flight observation
    /// callbacks no-op (generation bump), the observers end, and the
    /// chunker's buffered text is dropped. The reply itself keeps streaming
    /// into the chat; after the alert, voice listens again.
    @MainActor
    private func detachFromSpokenReply() {
        responseSpeakGeneration += 1
        cancelAssistantObservers()
        activeAssistantIndex = nil
        spokenCharCursor = 0
        textChunker.reset()
    }

    /// AI is "busy with the user's response" when an LLM stream is in
    /// flight OR the synthesizer is still draining a non-trigger
    /// response. Triggers wait in the queue until both are clear.
    ///
    /// Also treat the USER as busy when they are
    /// mid-utterance (state .listening with a non-empty partial
    /// transcript). Otherwise a trigger firing
    /// during the user's spoken sentence calls
    /// `playSpokenTriggerNow()`, which wipes `partialTranscript`,
    /// erasing the in-progress dictation ("alerts wipe out my message").
    @MainActor
    func isBusyWithUserResponse() -> Bool {
        VoiceTurnPolicy.isBusyWithUserResponse(
            state: state,
            hasInFlightLLMTask: llmTask != nil,
            isStreamingResponse: assistantViewModel.isStreaming,
            synthesizerIsSpeaking: coachCue.isBusy,
            hasPartialTranscript: !partialTranscript.isEmpty
        )
    }

    /// Drain the next pending trigger now if the AI is idle. Called
    /// from the synth `didFinish` delegate so triggers fire as soon
    /// as the in-flight response completes. True when one started.
    @MainActor
    @discardableResult
    func drainPendingTriggersIfIdle() -> Bool {
        guard !pendingTriggers.isEmpty, !isBusyWithUserResponse(), let next = pendingTriggers.popFirst() else { return false }
        switch next {
        case .spokenLiteral(let msg):
            playSpokenTriggerNow(message: msg)
        case let .aiPrompt(prompt, fallback):
            playAIPromptTriggerNow(prompt: prompt, fallback: fallback)
        }
        return true
    }
}

/// Whether an automatic AI line (a coach check-in, an interval call) may go
/// to the model: Flo is on, its notice accepted, and the provider has
/// data-sharing consent. The skip is logged with its reason.
enum InterjectionGate {
    @MainActor
    static func maySend(to provider: ProviderID, disclaimerAccepted: Bool, services: VoiceServices) -> Bool {
        guard AssistantViewModel.aiIsAllowed(
            disclaimerAccepted: disclaimerAccepted, settings: services.settingsManager.settings
        ) else {
            debugLog("[VoiceConv] interjection skipped — Flo is off or its notice isn't accepted", level: .info)
            return false
        }
        guard !services.providerConsentTracker.requiresConsent(provider) else {
            debugLog("[VoiceConv] interjection skipped — \(provider.rawValue) has no data-sharing consent", level: .warning)
            return false
        }
        return true
    }
}
