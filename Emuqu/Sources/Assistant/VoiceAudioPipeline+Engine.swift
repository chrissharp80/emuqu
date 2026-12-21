import AVFoundation
import Foundation
import Speech
import UIKit

// The audio-pipeline lifecycle — engine start/stop, recognition task setup and
// restart.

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

    /// Tears down any existing task + request, then resets the per-task
    /// diagnostic counters so the next 1110 tells us truthfully whether audio
    /// was flowing THIS task.
    @MainActor
    func startFreshRecognitionTask() {
        guard let recognizer = controller.recognizer else { return }
        controller.recognitionTask?.cancel()
        controller.recognitionTask = nil
        controller.recognitionRequest?.endAudio()
        let request = makeRecognitionRequest(for: recognizer)
        controller.recognitionRequest = request
        controller.buffersSinceTaskStart = 0
        controller.peakRMSSinceTaskStart = 0
        controller.lastBufferRMS = 0
        controller.recognitionTaskGeneration += 1
        let generation = controller.recognitionTaskGeneration
        debugLog("[VoiceConv] new recognition task started (onDevice=\(request.requiresOnDeviceRecognition))")
        controller.recognitionTask = recognizer.recognitionTask(with: request) { @Sendable [weak controller] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            Task { @MainActor [weak controller] in
                controller?.audio.applyRecognition(text: text, isFinal: isFinal, error: error, generation: generation)
            }
        }
    }

    /// The task a finalized turn ended goes to the turn's wait first
    /// (`resolveFinalWait`), so its final result, or an error such as 1110
    /// after `endAudio()`, never reaches the error handling below.
    ///
    /// A task this pipeline replaced or tore down still calls back: with its
    /// cancellation (kLSRErrorDomain:301, which `handleRecognitionError`
    /// restarts on) or a late result. Acting on it would restart recognition
    /// over the fresh task, dropping the audio it had buffered (the start of
    /// the user's turn), or write the old transcript over the new turn's. Only
    /// the current task's callbacks count.
    @MainActor
    func applyRecognition(text: String?, isFinal: Bool, error: Error?, generation: Int) {
        if generation == controller.finalizingGeneration {
            resolveFinalWait(text: text, isFinal: isFinal, error: error)
            return
        }
        guard generation == controller.recognitionTaskGeneration, controller.recognitionRequest != nil else { return }
        if let error {
            reportRecognitionError(error as NSError)
        } else if let text, isFinal, controller.state == .listening {
            handleTaskEnded(finalText: text)
        } else if let text {
            handleTranscription(text)
        }
    }

    /// The finalizing task called back: its final result ends the turn's
    /// wait with the final text, an error ends it with the partial, and a
    /// late partial is kept for a wait that runs out.
    @MainActor
    private func resolveFinalWait(text: String?, isFinal: Bool, error: Error?) {
        guard isFinal || error != nil else {
            if let text { controller.partialTranscript = text }
            return
        }
        let result = isFinal ? (text ?? controller.partialTranscript) : controller.partialTranscript
        if let error { debugLog("[VoiceConv] recognition error after the turn's audio ended: \((error as NSError).domain):\((error as NSError).code) — sending the partial") }
        controller.finalResultLatch?.deliver(result)
        controller.finalizingGeneration = nil
        controller.finalResultLatch = nil
    }

    /// The current task ended on its own while listening (the recognizer
    /// ends a task after a stretch of silence): a non-empty final result is
    /// the user's turn; an empty one leaves nothing to send, so a fresh task
    /// takes over. A turn already handed over for transcription
    /// (`turnStartedAt` cleared by `finalizeUserTurn`) is left alone.
    @MainActor
    private func handleTaskEnded(finalText: String) {
        guard controller.turnStartedAt != nil else {
            debugLog("[VoiceConv] recognition task ended while the turn is being transcribed — left to that transcription")
            return
        }
        guard !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            debugLog("[VoiceConv] recognition task ended with an empty final result while listening — starting a fresh task")
            startFreshRecognitionTask()
            controller.turnStartedAt = Date()
            return
        }
        debugLog("[VoiceConv] recognition task delivered its final result while listening — finalising")
        handleTranscription(finalText)
        finalizeEndedTask()
    }

    /// Prefer on-device recognition when supported — works offline, is
    /// faster, and avoids the silent failure when the device can't reach
    /// Apple's server-side controller.recognizer.
    ///
    /// When the recognizer has no on-device model for the locale, the audio
    /// goes to Apple's speech service. The speech-recognition permission
    /// prompt (`NSSpeechRecognitionUsageDescription`) tells the user on-device
    /// recognition is used only where the device and language support it, and
    /// every task logs which path it took (`onDevice=`).
    ///
    /// `.search` biases the language model toward shorter chat-style
    /// utterances rather than long-form prose. Per Apple Developer Forums
    /// / Voice + Speech researchers: this commits faster than `.dictation`
    /// in interactive contexts.
    private func makeRecognitionRequest(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if #available(iOS 16.0, *) { request.addsPunctuation = true }
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.taskHint = .search
        return request
    }

    /// Log a controller.recognizer failure at the right volume, then hand it to
    /// `handleRecognitionError` for recovery.
    ///
    /// Log-level gating. The 1110 "No speech detected" error
    /// fires NORMALLY when the user is silent OR when we're in `.speaking`
    /// (TTS is playing, mic is suppressed by half-duplex), so it would
    /// otherwise flood the log. Promote to .warning ONLY when the code
    /// isn't 1110 (truly anomalous), or when we were listening and zero
    /// audio buffers arrived — which suggests the audio engine actually
    /// died. Otherwise demote to .info so the diagnostic detail still ships
    /// but doesn't drown the log.
    private func reportRecognitionError(_ nsError: NSError) {
        let isSilenceCode = nsError.code == 1110 && nsError.domain == "kAFAssistantErrorDomain"
        let mightBeRealProblem = !isSilenceCode || (controller.state == .listening && controller.buffersSinceTaskStart == 0)
        let logLevel: DebugLogger.LogLevel = mightBeRealProblem ? .warning : .info
        debugLog("[VoiceConv] recognition error: \(nsError.domain):\(nsError.code) — \(nsError.localizedDescription)", level: logLevel)
        logAudioPipelineDiagnostic(level: logLevel)
        handleRecognitionError(nsError)
    }

    /// Enrich the warning with audio-pipeline controller.state so the exported error
    /// catalog (which filters to warnings/errors) tells us WHY the recogniser
    /// reported no speech:
    ///   • buffers=0            → mic tap dead; audio route or engine is broken.
    ///   • buffers>0, peak<0.01 → mic heard silence; phone in pocket, wrong
    ///                            route, user far away.
    ///   • buffers>0, peak>0.05 → audio flowed with real energy but Apple's
    ///                            recogniser didn't classify it as speech.
    ///
    /// This dump (buffers / peakRMS / engine controller.state /
    /// port type) is user-environment-fingerprinting in os_log if it ships in
    /// Release. The error code itself is always logged by the caller so a
    /// triage grep finds the failure; only the dump is DEBUG-only.
    private func logAudioPipelineDiagnostic(level: DebugLogger.LogLevel) {
        #if DEBUG
        let engineRunning = controller.audioEngine.isRunning
        let route = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? "unknown"
        let diag = "buffers=\(controller.buffersSinceTaskStart) peakRMS=\(String(format: "%.4f", controller.peakRMSSinceTaskStart)) lastRMS=\(String(format: "%.4f", controller.lastBufferRMS)) engine=\(engineRunning) route=\(route) state=\(controller.state)"
        debugLog("[VoiceConv] recognition error diagnostic: \(diag)", level: level)
        #endif
    }

    @MainActor
    func handleRecognitionError(_ error: NSError) {
        guard shouldRestartRecognition(after: error) else { return }
        // Cooldown guard — if we just restarted, don't loop.
        if let last = controller.lastRecognitionRestartAt,
           Date().timeIntervalSince(last) < controller.recognitionRestartCooldownSec {
            return
        }
        controller.lastRecognitionRestartAt = Date()
        debugLog("[VoiceConv] restarting recognition task after \(error.domain):\(error.code)")
        startFreshRecognitionTask()
    }

    /// Deliberately NOT a permissive `default → restart`. A permissive
    /// default would mean ANY error during .listening triggers a fresh
    /// recognition task, including transient errors where the
    /// existing task is about to deliver a final result. That
    /// kills in-flight transcription mid-utterance and makes
    /// recognition feel sluggish / drop words. A 1.5 s cooldown
    /// is not enough: the cancel-and-restart cycle itself drops
    /// any audio buffered in the task's internal pipeline.
    ///
    /// So: restart ONLY on the two known-safe
    /// codes (1110 "no speech" + 301 "cancelled"). Other errors
    /// mean the task is genuinely terminating; the next user
    /// turn's natural begin will start a fresh task. The
    /// "voice silently dies" failure mode is handled by the
    /// task-end handling (`handleTaskEnded`) and the first-partial /
    /// stalled-transcript watchdogs
    /// in VoiceAudioPipeline+Audio.swift, which
    /// are smarter about distinguishing dead-task from
    /// healthy-but-quiet states.
    ///
    /// Restarting the recognition task while TTS is playing
    /// thrashes AVAudio: every restart re-arms the mic loop, which competes
    /// with the speech synthesiser for the audio session and can interrupt
    /// playback mid-sentence. Only restart while we're genuinely listening;
    /// the natural .speaking → .listening transition at TTS end re-arms
    /// recognition cleanly.
    @MainActor
    private func shouldRestartRecognition(after error: NSError) -> Bool {
        VoiceTurnPolicy.shouldRestartRecognition(
            errorDomain: error.domain, errorCode: error.code, state: controller.state
        )
    }

    @MainActor
    func handleTranscription(_ text: String) {
        controller.partialTranscript = text
        // Track transcript growth as a SECONDARY commit signal (primary is
        // RMS-VAD silence). Without this backup, ambient noise that keeps the
        // RMS detector alive can prevent a turn from ever finalising even
        // though the recogniser has long since stopped picking up new words.
        if text.count != controller.lastTranscriptLength {
            controller.lastTranscriptLength = text.count
            controller.lastTranscriptGrowthAt = Date()
        }
    }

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

    /// Without echo cancellation the speaker's own audio can trip the input's
    /// feedback protection and leave the mic muted until the engine is
    /// rewired, so each turn rebuilds it (`ensureSessionEngine`), which also
    /// tries voice processing again.
    @MainActor
    private func stopEngineForRebuild() {
        guard controller.enginePhase == .running else { return }
        debugLog("[VoiceConv] no echo cancellation this turn: rebuilding the engine")
        removeEngineConfigurationObserver()
        controller.enginePhase = .stopped
    }

    /// Builds the engine when the session has none running. A build that
    /// fails says so and ends voice.
    @MainActor
    private func ensureSessionEngine() -> Bool {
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
