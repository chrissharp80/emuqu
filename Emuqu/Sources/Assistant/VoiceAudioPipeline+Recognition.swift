// The speech recognition task: starting a fresh one per turn, routing its
// callbacks, and when an error restarts it.

import AVFoundation
import Foundation
import Speech
import UIKit

extension VoiceAudioPipeline {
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
    /// in VoiceAudioPipeline+UserTurn.swift, which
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
}
