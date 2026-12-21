import AVFoundation
import Foundation
import os
import Speech
import UIKit

// Text-to-speech, permissions and the voice system prompt. The input side —
// start cue, interruption recovery, and streaming observation — lives in
// `VoiceAudioPipeline+TranscriptDispatch.swift`.

extension VoiceConversationController {
    // MARK: - TTS

    /// Hallucination guard. Before TTS, scan
    /// the chunk for numeric claims that contradict the live
    /// workout snapshot or the app's own values (TSB / ATL / CTL / ACWR,
    /// RMSSD, recovery score) and rewrite the offending span to the
    /// verified value. Logs every correction so we have observability
    /// on how often the model fabricates.
    ///
    /// Routes through TTSTextNormalizer instead of
    /// PhoneticOverrides directly. The normalizer composes:
    ///   • domain abbreviations (BPM, HRV, VO2, Z1-Z5, etc.)
    ///   • pace strings ("8:45/mi" → "eight forty-five per mile")
    ///   • years ("2026" → "twenty twenty-six")
    ///   • ZIP code spell-out (handled inside PhoneticOverrides)
    ///   • homograph IPA hints ("live" → /laɪv/, AI-authored markup)
    /// PhoneticOverrides is the FINAL stage — it sees post-normalized
    /// text and emits the NSAttributedString.
    ///
    /// The line goes to the speech output (`speechOutput`), which plays it
    /// through the voice engine while a session runs. Every synthesizer
    /// call it makes goes through the SafeObjC shims: after a phone-call
    /// interruption the synthesizer can raise NSInternalInconsistencyException,
    /// which Swift's `try` doesn't catch.
    /// `voice` overrides `bestVoice` for scripted coach cues, which are
    /// localized to the app language rather than the AI's reply language.
    /// It is nil when that voice isn't cached yet, so `scripted` says what
    /// the line is.
    ///
    /// The spoken-form expansions ("zone one", "per minute") are English, so
    /// they apply only when the voice is. With no voice chosen yet the
    /// utterance speaks with the system default voice, the one for the
    /// device's current language, so that language decides.
    ///
    /// A line that fails to queue gets no `didFinish`; for a scripted trigger
    /// line that is what restores the pre-trigger state, so it is settled
    /// here instead (`settleUnspokenTriggerLine`). A coach line (in
    /// `.triggerSpeaking`) claims the cue audio session first (`coachCue`).
    /// Returns the utterance queued on the speech output, or nil when the line
    /// went to the coach cue or failed to queue.
    ///
    /// `numbersVerified` is true for text read from the chat turn, whose
    /// numbers the chat pipeline checked before it showed them
    /// (`StreamTextBuffer`): checking them again a moment later against a
    /// live value that has moved would make the spoken number differ from
    /// the saved one.
    @discardableResult
    func speak(_ text: String, voice: AVSpeechSynthesisVoice? = nil, scripted: Bool = false, numbersVerified: Bool = false) -> AVSpeechUtterance? {
        let scrubbed = perimeterScrubbed(text, continuing: &textChunker.safetyCopy)
        let guarded = numbersVerified ? scrubbed : applyHallucinationGuard(to: scrubbed)
        return queueGuarded(guarded, voice: voice, scripted: scripted)
    }

    /// The app's own line that a "yes" is bound to (a confirmation question
    /// quoting what the user would agree to), spoken word for word or not at
    /// all. It runs the same output perimeter as every other line; when the
    /// scrub, the hallucination guard or authored pronunciation markup would
    /// make the user hear other words than the question says, nothing is
    /// spoken and nil comes back, so the question stays undelivered and no
    /// yes can confirm it.
    func speakVerbatim(_ text: String, voice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance? {
        let guarded = applyHallucinationGuard(to: perimeterScrubbed(text, continuing: &textChunker.safetyCopy))
        guard Self.isSpokenWordForWord(text, guarded: guarded) else {
            debugLog("[VoiceConv] confirmation question of \(text.count) characters would not be spoken word for word; left unasked", level: .warning)
            return nil
        }
        return queueGuarded(text, voice: voice, scripted: true)
    }

    /// Whether speaking `text` says exactly its words: the output perimeter
    /// left it as it was (`guarded`), and it carries no `[[word|IPA]]`
    /// markup, which shows one word and voices another.
    static func isSpokenWordForWord(_ text: String, guarded: String) -> Bool {
        guarded == text && PhoneticOverrides.stripForDisplay(text) == text
    }

    /// Normalise an already guarded line and queue it (`speak`).
    private func queueGuarded(_ guarded: String, voice: AVSpeechSynthesisVoice?, scripted: Bool) -> AVSpeechUtterance? {
        let chosenVoice = voice ?? bestVoice
        let english = (chosenVoice?.language ?? AVSpeechSynthesisVoice.currentLanguageCode()).hasPrefix("en")
        // Scripted lines (coach triggers, the recovery line) are not Flo's
        // reply, so they don't get the "Flo here. <Model>." preamble.
        let isScripted = scripted || state == .triggerSpeaking
        let attributed = TTSTextNormalizer.normalize(isScripted ? guarded : announced(guarded), english: english)
        let utterance = Self.makeUtterance(attributed, voice: chosenVoice)
        guard state != .triggerSpeaking else {
            coachCue.speak(utterance) { [weak self] in self?.settleUnspokenTriggerLine() }
            return nil
        }
        guard !speechOutput.speak(utterance) else { return utterance }
        debugLog("[VoiceConv] speech output refused a TTS chunk (skipping it)", level: .warning)
        settleUnspokenTriggerLine()
        return nil
    }

    /// A scripted trigger line (`playSpokenTriggerNow`) that failed to queue
    /// leaves nothing playing and no `didFinish` coming, so voice would stay
    /// in `.triggerSpeaking` with the mic shut and the talk button ignored.
    /// Finish it as `didFinish` would have: play the next queued trigger or
    /// restore the prior state. An AI interjection (`llmTask` set) is left to
    /// `finishInterjection`, which settles the state when its stream ends.
    private func settleUnspokenTriggerLine() {
        guard state == .triggerSpeaking, llmTask == nil, !coachCue.isBusy else { return }
        finishTriggerSpeech()
    }

    /// One TTS utterance at the conversation rate. Pre/post delays are
    /// deliberately ZERO — any non-zero value introduces an audible gap
    /// between streamed sentence chunks and breaks the flow. The speech
    /// output plays back-to-back utterances in order.
    private static func makeUtterance(_ attributed: NSAttributedString, voice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(attributedString: attributed)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        return utterance
    }

    /// The first audible chunk of Flo's replies in each voice
    /// session prepends "Flo here." so the user hears WHO is
    /// speaking before content. Subsequent chunks drop the preamble
    /// so the conversation doesn't sound like a robot reciting its
    /// own name every other line.
    ///
    /// It also names the MODEL handling the session, so the user
    /// knows whether Apple or a cloud model is talking. Voice routing
    /// is session-sticky to the user's primary cloud (or Apple when no
    /// cloud is configured), so naming the model once at session start
    /// settles that question without spoken UI instructions.
    /// Brief — one or two words appended to the existing preamble.
    private func announced(_ guarded: String) -> String {
        guard !hasAnnouncedSubsystem else { return guarded }
        hasAnnouncedSubsystem = true
        let modelTag = currentModelDisplayName()
        let preamble = AssistantSubsystem.voiceConversation.voiceAnnouncement
        // "Flo here. Sonnet." — the preamble is a whole sentence, so the
        // model name follows as its own rather than after a comma
        // ("Flo here., Sonnet.").
        return (modelTag.isEmpty ? preamble : "\(preamble) \(modelTag).") + " " + guarded
    }

    /// Stops the speech and ends every coach line's audio-session hold.
    /// A confirmation question still queued or playing is cut off, so it
    /// was not asked (`confirmationLineEnded`).
    func stopSynthesizer() {
        spokenConfirmation = nil
        speechOutput.cancel()
        coachCue.stopAll()
    }

    /// The app's confirmation question (`speakConfirmationQuestionIfShown`)
    /// counts as asked only once its line has played to the end: then a
    /// "yes" answers a question the user heard. A line cancelled or cut off
    /// by a stop leaves the request undelivered, so no yes can confirm it.
    func confirmationLineEnded(_ line: ObjectIdentifier, finished: Bool) {
        guard let spoken = spokenConfirmation, ObjectIdentifier(spoken.utterance) == line else { return }
        spokenConfirmation = nil
        if finished { assistantViewModel.actionConfirmations.markSpoken(promptTurnID: spoken.turnID) }
    }

    /// Short audible
    /// model identity for the voice-session preamble. Names the model
    /// that is answering this turn — the provider and model stamped on
    /// the reply being spoken, which routing (Apple selected → a consented
    /// cloud for voice) or a fallback may have changed from the picker's
    /// selection — and trims it to a 1-2 word form that sits naturally in
    /// "Flo here. Sonnet."-style preambles.
    ///
    /// Apple Intelligence is the wordy one, so it's just "Apple". Anthropic's
    /// "Sonnet" / "Haiku" / "Opus" and OpenAI's "GPT-5" / "GPT-5 mini" all
    /// reduce cleanly to the display name's first word.
    func currentModelDisplayName() -> String {
        let (providerID, displayName) = respondingModel()
        switch providerID {
        case .apple: return "Apple"
        case .anthropic: return displayName.split(separator: " ").first.map(String.init) ?? "Claude"
        case .openai: return displayName.split(separator: " ").first.map(String.init) ?? "GPT"
        case .gemini: return "Gemini"
        case .grok: return "Grok"
        case .deepseek: return "DeepSeek"
        }
    }

    /// The provider and model display name of the reply being spoken, or
    /// the picker's selection when no reply turn is active.
    private func respondingModel() -> (ProviderID, String) {
        let turns = assistantViewModel.turns
        guard let index = activeAssistantIndex, turns.indices.contains(index),
              let providerID = turns[index].providerID else {
            return (assistantViewModel.activeProviderID, assistantViewModel.activeModelDisplayName)
        }
        let name = turns[index].modelID.map {
            services.providerRegistry.displayName(forApiID: $0, providerID: providerID)
        } ?? providerID.displayName
        return (providerID, name)
    }

    /// Hallucination-guard pre-flight: the one reply check the chat
    /// pipeline also runs (`MetricsVerifier.verifyReply`), against the same
    /// values (`VoiceServices.verifiedAppState`: the live workout broker,
    /// training load, the overnight and last night's sleep, as the reply's
    /// own provider may see them, since the corrected reply is history it is
    /// sent again), so the user
    /// hears the verified value. Replaces each contradicting span and
    /// records the correction, so the next turn's system prompt tells the
    /// model it was corrected. The utterances already spoken in this reply
    /// are read with it (`SpokenTextChunker.verifiedReply`), so a number is
    /// placed by what was said before it, as in the chat, and the user's
    /// messages the reply answers are read as the chat reads them.
    func applyHallucinationGuard(to text: String) -> String {
        let sharing = HealthDataSharing.forProvider(respondingModel().0)
        let state = services.verifiedAppState(sharing: sharing).answering(replyAt: activeAssistantIndex, in: assistantViewModel.turns)
        let result = MetricsVerifier.verifyReply(text, after: textChunker.verifiedReply, against: state)
        let guarded = result.correctedText ?? text
        textChunker.verifiedReply += guarded + "\n"
        guard !result.discrepancies.isEmpty else { return text }
        debugLog(MetricsVerifier.formatForLog(result.discrepancies), level: .warning)
        MetricsVerifier.recordCorrections(result.discrepancies)
        return guarded
    }

    /// Push-to-talk / "send now" — forces the current listening turn to
    /// commit whatever transcript exists, regardless of VAD or silence
    /// state. PTT fallback: users need a visible lever when wind,
    /// sustained noise, or a recognizer stall keeps the turn from
    /// auto-finalising. No-op if the controller isn't currently listening.
    @MainActor
    func forceFinalizeTurn() {
        guard state == .listening else { return }
        debugLog("[VoiceConv] forceFinalizeTurn (PTT) — user-driven commit")
        finalizeUserTurn()
    }

    /// Public hook for "Stop" UI actions that live outside the voice flow
    /// (e.g. the chat Stop button). Kills the synthesizer AND drops any
    /// queued streaming observers so tokens arriving after Stop don't get
    /// re-queued for TTS. Safe to call when voice is idle — it's a no-op
    /// for the speaking-state transition path, but we ALWAYS bump the
    /// generation token + tear observers down so a stale observation
    /// callback can't queue a sneaky last utterance after stop.
    ///
    /// Race the generation guard closes: the user taps Stop, we stop the
    /// speech output + `cancelAssistantObservers()`,
    /// but an observation callback already on the runloop fires AFTER removeAll
    /// returns and pushes one more chunk into `speak(_:)`, which would play
    /// it. Bumping
    /// `responseSpeakGeneration` lets the late callback drop on the floor
    /// instead of pushing through. The generation bump therefore comes FIRST,
    /// which guarantees any callback that hasn't yet returned no-ops even
    /// if it's mid-execution.
    ///
    /// A reply stopped while voice was speaking it reopens the mic for the
    /// user's next turn, in the same call: the engine keeps running across
    /// turns, so only the recognition request is swapped. Voice's own
    /// teardown and interrupt silence the reply without that restart
    /// (`silenceSpokenReply`). Callers: the chat's Stop (`AssistantViewModel
    /// .cancel()`), and through it `stopTurnIfSharingWasWithdrawn` and
    /// `clearConversation`; and a route change cutting the reply.
    @MainActor
    func stopAnyOngoingSpeech() {
        let wasSpeaking = state == .speaking
        silenceSpokenReply()
        guard wasSpeaking else { return }
        beginUserTurn()
    }

    /// Stops the spoken reply and drops what was still to be spoken: the
    /// generation bump first (see `stopAnyOngoingSpeech`), then the
    /// synthesizer, the chunker and the stream observers. Never reopens the
    /// mic.
    @MainActor
    func silenceSpokenReply() {
        responseSpeakGeneration += 1
        stopSynthesizer()
        textChunker.reset()
        cancelAssistantObservers()
        activeAssistantIndex = nil
        spokenCharCursor = 0
    }

    // MARK: - Permissions

    /// Speech recognition, then the microphone (`VoicePermissionGate`); a
    /// refusal is surfaced in `permissionError`.
    func ensurePermissions() async -> Bool {
        guard let denial = await VoicePermissionGate.denialMessage() else { return true }
        permissionError = denial
        return false
    }

    // MARK: - System prompt

    func buildSystemPrompt() -> String {
        VoiceCoachPrompt.interjectionPrompt
    }
}

// MARK: - AVSpeechSynthesizerDelegate and speech playback

// Every delegate callback is `nonisolated` and hops to the main actor with
// `Task { @MainActor in }`, so the conformance needs no `@preconcurrency`.
//
// A line the speech output renders into the voice engine is reported by the
// output itself, once its audio has been played back
// (`speechUtterancePlayedBack`); the synthesizer's callbacks for it only tell
// the output that rendering ended. A line the synthesizer plays on its own
// (voice idle, or the output's `speak()` fallback) is reported by
// `didFinish`.
extension VoiceConversationController: SpeechPlaybackObserver {
    /// A line played by the synthesizer itself starts the barge-in grace
    /// period when the reply's first one starts. Lines played through the
    /// engine stamp it from the output (`speechPlaybackStarted`).
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let line = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard !self.speechOutput.isRendering(line), self.ttsStartedAt == nil else { return }
            self.ttsStartedAt = Date()
        }
    }

    /// A coach line's finish or cancel also ends its audio-session hold.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let line = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard !self.speechOutput.utteranceEnded(line) else { return }
            self.lineFinished(line)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let line = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard !self.speechOutput.utteranceEnded(line) else { return }
            self.coachCue.lineEnded(line)
            self.confirmationLineEnded(line, finished: false)
        }
    }

    /// The idle → playing moment of the speech output: barge-in's grace
    /// period runs from here, so a reply resuming after a pause gets it again.
    func speechPlaybackStarted() {
        ttsStartedAt = Date()
    }

    func speechUtterancePlayedBack(_ utterance: ObjectIdentifier) {
        lineFinished(utterance)
    }

    /// A line was heard to the end: its coach hold ends, a confirmation
    /// question counts as asked, and once nothing is left to play the
    /// conversation moves on. During trigger preemption the prior state is
    /// restored. The busy check runs on the speech output itself: a line
    /// queued meanwhile keeps the speaking state.
    func lineFinished(_ line: ObjectIdentifier) {
        coachCue.lineEnded(line)
        confirmationLineEnded(line, finished: true)
        guard !coachCue.isBusy else { return }
        switch state {
        case .triggerSpeaking where llmTask == nil: finishTriggerSpeech()
        case .speaking where llmTask == nil: finishResponseSpeech()
        default: break
        }
    }

    /// Chain pending triggers before restoring the prior state.
    /// Multiple alerts queued during a long user response play
    /// one-after-another instead of each restoring → re-listening → next
    /// preempting.
    ///
    /// A prior of `.triggerSpeaking` is a trigger that started while an
    /// earlier one's line had finished and listening was about to resume
    /// (its prior was a live conversation; one whose prior was idle goes
    /// straight to `.idle`), so it resumes listening too rather than leaving
    /// the mic running under an idle state. A prior of `.starting` (`toggle`) starts voice.
    @MainActor
    func finishTriggerSpeech() {
        if drainPendingTriggersIfIdle() { return }
        let prior = preemptedState ?? .idle
        preemptedState = nil
        if prior == .listening || prior == .speaking || prior == .triggerSpeaking { return resumeListening() }
        state = .idle
        if prior == .starting { Task { await start() } }
    }

    /// Critical: only restart listening when BOTH the speech output
    /// has played everything back AND the LLM has stopped producing tokens.
    /// Without this guard, playback can briefly run dry between sentences
    /// while the LLM is still streaming new tokens, and the next sentence
    /// would land in the user's turn.
    ///
    /// Drain any triggers that piled up during the user's
    /// response BEFORE re-arming the mic. Otherwise the user starts speaking
    /// again and the queued alerts never get a chance.
    @MainActor
    func finishResponseSpeech() {
        if assistantViewModel.isStreaming {
            debugLog("[VoiceConv] synth idle but LLM still streaming — holding off mic restart")
            return
        }
        if textChunker.hasPendingContent {
            debugLog("[VoiceConv] synth idle but spoken buffer not empty — holding off mic restart")
            return
        }
        if drainPendingTriggersIfIdle() { return }
        resumeListening()
    }

    /// Opens the user's turn once the last line has been played back (the
    /// speech output's played-back completion, not the synthesizer's render
    /// end), when the conversation is still in a speaking state and nothing
    /// is left to play.
    @MainActor
    func resumeListening() {
        guard !coachCue.isBusy else { return }
        switch state {
        case .speaking, .triggerSpeaking:
            beginUserTurn()
        default:
            break
        }
    }

    /// Hands-free interrupt during AI speech. Three gates, ALL required:
    ///   1. Grace period — first 600ms of played audio is immune, so the
    ///      AI's first syllables can't retrigger interrupt.
    ///   2. Sustained loud voice — RMS above threshold for bargeInSustainedSec
    ///      continuously. Single peaks (cough, car horn, footstep) don't
    ///      sustain long enough. Necessary but not sufficient: wind, a
    ///      passing truck, a barking dog all sustain loud RMS too.
    ///   3. At least `bargeInMinNewWords` recognized words appeared in the
    ///      transcript AFTER TTS started. This is the critical gate: noise
    ///      doesn't decode into words; only speech does. Requiring the user
    ///      say "hey stop" or "never mind" rather than clear their throat is
    ///      the right trade — if they really want to interrupt, two words
    ///      is nothing; but it kills every wind/car/gnat false positive.
    ///
    /// The reply's own audio is taken out of the mic signal by the voice
    /// engine's voice processing (`buildSessionEngine`), so words decoded
    /// while it plays are the user's.
    ///
    /// Gate 0 is the speech output having audio to play — CRITICAL: only
    /// fire barge-in while speech is actually playing. During the "thinking"
    /// window between send() and the first sentence, any ambient noise would
    /// otherwise trigger interrupt() and cancel the in-flight LLM response —
    /// users see this as "I speak but nothing comes back".
    ///
    /// Gate 3 counts WORDS rather than characters because the recognizer
    /// occasionally emits single-char punctuation or corrections that don't
    /// represent actual speech. Gate 4, only while the reply's audio is not
    /// taken out of the mic signal (`echoCancelled` false), is the echo
    /// guard: new words that are the AI's own speech leaking through the mic
    /// do not interrupt. A crisis or emergency report that interrupts is
    /// answered, not dropped (`VoiceEchoHeuristics.mustReachGuard`).
    @MainActor
    func checkForBargeIn() {
        guard state == .speaking else { return }
        guard speechOutput.hasUnplayedAudio else { return }
        guard let ttsStart = ttsStartedAt,
              Date().timeIntervalSince(ttsStart) > bargeInGracePeriodSec else { return }
        guard let lastSub = lastSubBargeInRMSAt,
              Date().timeIntervalSince(lastSub) >= bargeInSustainedSec else { return }
        let newWords = Self.wordCount(partialTranscript) - bargeInBaselineWordCount
        guard newWords >= bargeInMinNewWords else { return }
        let candidate = String(partialTranscript.dropFirst(bargeInBaselineLength))
        let mustAnswer = VoiceEchoHeuristics.mustReachGuard(candidate, lastAssistantTurn: currentResponseText)
        guard mustAnswer || echoCancelled || !isLikelyEchoOfCurrentResponse(candidate) else { return }
        debugLog("[VoiceConv] 🛑 barge-in: \(newWords) new words decoded during sustained loud audio (\(String(format: "%.1f", Date().timeIntervalSince(lastSub)))s) — interrupting AI")
        interrupt(answering: mustAnswer ? candidate : nil)
    }

    /// Thin wrappers over `VoiceEchoHeuristics`, which owns the tokeniser and
    /// the thresholds. These supply the controller state each comparison runs
    /// against; the comparison itself is pure and tested.
    static func wordCount(_ text: String) -> Int {
        VoiceEchoHeuristics.wordCount(text)
    }

    /// Echo check specifically for in-flight TTS — compares against what the
    /// AI has STREAMED during the current turn, not what it said last turn.
    @MainActor
    func isLikelyEchoOfCurrentResponse(_ candidate: String) -> Bool {
        VoiceEchoHeuristics.isEchoOfInFlightResponse(
            candidate: candidate,
            streamedSoFar: currentResponseText
        )
    }

    /// Is `transcript` substantially the same text as the last thing the AI
    /// just said? Drops "echo" turns where the mic caught the speaker's tail
    /// audio.
    @MainActor
    func looksLikeEcho(of transcript: String) -> Bool {
        let lastAssistant = assistantViewModel.turns.last(where: { $0.role == .assistant })?.text ?? ""
        return VoiceEchoHeuristics.looksLikeEcho(
            transcript: transcript,
            ofLastAssistantTurn: lastAssistant
        )
    }

    /// Used by the medical-refusal echo trap to tell a partial echo of the
    /// spoken refusal (high overlap) from a genuinely new question (low).
    func echoOverlapRatio(transcript: String, against reference: String) -> Double {
        VoiceEchoHeuristics.overlapRatio(of: transcript, against: reference)
    }
}

// MARK: - TTS voice choice

/// Picks the voice the conversation speaks with. Kept off
/// `VoiceConversationController` (which holds the result in `bestVoice`): it
/// reads no controller state.
///
/// The lookup enumerates the installed voices, which IPCs into the speech
/// service and can block for seconds while it starts, so `bestVoice(for:)`
/// runs off the main actor (the controller calls it from a detached task) and
/// caches its answer per language for the rest of the launch.
enum ConversationVoicePicker {
    /// The app's language, the one the recognizer listens in
    /// (`VoiceConversationController.recognizerLocale`) and the AI replies
    /// in, not the device's: with the app set to Japanese on an English
    /// phone, the reply is read by a Japanese voice.
    ///
    /// Honors the user's "force English AI" setting for
    /// voice synthesis too. Without this a Japanese-locale phone
    /// would speak with a Japanese voice even when the AI's text was being
    /// forced to English by the system prompt override.
    @MainActor
    static func preferredLanguage(forceEnglish: Bool) -> String { forceEnglish ? "en-US" : LanguageManager.appLocale.language.maximalIdentifier
    }

    /// The voice for `preferredLanguage`: the best installed one, or the
    /// system's voice for the language when none is installed. Enumerates on
    /// the calling thread the first time a language is asked for, so call it
    /// off the main actor.
    static func bestVoice(for preferredLanguage: String) -> AVSpeechSynthesisVoice? {
        if let cached = cache.withLock({ $0[preferredLanguage] }) { return cached }
        let voice = bestInstalledVoice(matching: preferredLanguage).map(logged)
            ?? AVSpeechSynthesisVoice(language: preferredLanguage)
            ?? AVSpeechSynthesisVoice(language: "en-US")
        if let voice { cache.withLock { $0[preferredLanguage] = voice } }
        return voice
    }

    /// Logs the installed voice picked, with a nudge when only the basic
    /// voice is installed.
    private static func logged(_ chosen: AVSpeechSynthesisVoice) -> AVSpeechSynthesisVoice {
        debugLog("[VoiceConv] selected TTS voice: \(chosen.name) (\(chosen.identifier)) quality=\(qualityName(chosen.quality))")
        // Helpful nudge if the device only has the basic voice installed.
        if chosen.quality == .default {
            debugLog("[VoiceConv] tip: only the default Apple voice is installed — Settings → Accessibility → Spoken Content → Voices → English → choose an Enhanced or Premium voice for a much more natural sound.", level: .warning)
        }
        return chosen
    }

    /// Voices already picked, by preferred language. A voice installed later
    /// in the launch is picked up at the next launch.
    private static let cache = OSAllocatedUnfairLock<[String: AVSpeechSynthesisVoice]>(initialState: [:])

    /// The best installed voice for the language (en-US, en-GB, en-AU all
    /// speak "en"), or nil when none is installed.
    ///
    /// Novelty voices (Bahh, Cellos, Trinoids, …) and any voice flagged
    /// personal are skipped — the latter need explicit user opt-in.
    ///
    /// Ranking, most important first: the preferred script (Mandarin in
    /// Simplified Chinese is not served by a Traditional-script Hong Kong or
    /// Taiwan voice), then the preferred region (an en-US enhanced voice beats
    /// an en-GB premium one for an en-US user), then quality (premium >
    /// enhanced > default), then a voice whose identifier doesn't include
    /// ".compact." (the small / robotic legacy ones).
    private static func bestInstalledVoice(matching preferredLanguage: String) -> AVSpeechSynthesisVoice? {
        let wanted = VoiceLanguage(preferredLanguage)
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            VoiceLanguage(voice.language).language == wanted.language
                && !voice.voiceTraits.contains(.isNoveltyVoice)
                && !voice.voiceTraits.contains(.isPersonalVoice)
        }
        return candidates.max { rank($0, for: wanted).lexicographicallyPrecedes(rank($1, for: wanted)) }
    }

    /// Sort key for `bestInstalledVoice`, compared in order: script match,
    /// region match, quality, not compact.
    private static func rank(_ voice: AVSpeechSynthesisVoice, for wanted: VoiceLanguage) -> [Int] {
        let language = VoiceLanguage(voice.language)
        return [
            language.script == wanted.script ? 1 : 0,
            language.region == wanted.region ? 1 : 0,
            qualityRank(voice.quality),
            voice.identifier.contains(".compact.") ? 0 : 1
        ]
    }

    /// A BCP-47 language tag expanded to its likely script and region
    /// ("zh-HK" → zh, Hant, HK; "en" → en, Latn, US), so tags written with
    /// and without them compare.
    private struct VoiceLanguage {
        let language: String?
        let script: String?
        let region: String?

        init(_ identifier: String) {
            let expanded = Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
            language = expanded.languageCode?.identifier
            script = expanded.script?.identifier
            region = expanded.region?.identifier
        }
    }

    static func qualityRank(_ q: AVSpeechSynthesisVoiceQuality) -> Int {
        switch q {
        case .premium: 3
        case .enhanced: 2
        case .default: 1
        @unknown default: 0
        }
    }

    static func qualityName(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium: "premium"
        case .enhanced: "enhanced"
        case .default: "default"
        @unknown default: "unknown"
        }
    }
}

// MARK: - Permissions

/// Speech-recognition and microphone permission checks for voice chat: logs
/// the current status, shows the system prompt when it is undetermined, and
/// says why voice can't start when either is refused.
@MainActor
enum VoicePermissionGate {
    /// nil when both are granted; otherwise the message to show. The mic is
    /// not checked once speech recognition is refused.
    static func denialMessage() async -> String? {
        if let denial = await speechRecognitionDenial() { return denial }
        return await micDenial()
    }

    private static var notGranted: String {
        String(localized: "Speech Recognition permission was not granted.", bundle: LanguageManager.appBundle)
    }

    /// Speech recognition: log the existing status, request when undetermined.
    private static func speechRecognitionDenial() async -> String? {
        let status = SFSpeechRecognizer.authorizationStatus()
        debugLog("[VoiceConv] current speech auth status: \(describe(status))")
        switch status {
        case .authorized:
            return nil
        case .notDetermined:
            return await requestSpeechAuthorization()
        case .denied:
            return String(localized: "Speech Recognition is denied. Open Settings → Emuqu → enable Speech Recognition.", bundle: LanguageManager.appBundle)
        case .restricted:
            return String(localized: "Speech Recognition is restricted on this device (e.g. by Screen Time or parental controls).", bundle: LanguageManager.appBundle)
        @unknown default:
            return notGranted
        }
    }

    /// Show the system prompt and report the outcome.
    private static func requestSpeechAuthorization() async -> String? {
        debugLog("[VoiceConv] requesting speech recognition authorization (should show prompt)…")
        // `@Sendable`: the framework does not promise the main queue for this
        // callback, and a main-actor closure asserts it on entry.
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status)
            }
        }
        debugLog("[VoiceConv] speech auth result: \(describe(status))")
        return status == .authorized ? nil : notGranted
    }

    /// Microphone. The app targets iOS 17+ so we use AVAudioApplication only.
    private static func micDenial() async -> String? {
        let status = AVAudioApplication.shared.recordPermission
        debugLog("[VoiceConv] current mic permission: \(describe(status))")
        let micNotGranted = String(localized: "Microphone permission was not granted.", bundle: LanguageManager.appBundle)
        switch status {
        case .granted:
            return nil
        case .undetermined:
            debugLog("[VoiceConv] requesting mic permission (should show prompt)…")
            let granted = await AVAudioApplication.requestRecordPermission()
            debugLog("[VoiceConv] mic permission result: \(granted ? "granted" : "denied")")
            return granted ? nil : micNotGranted
        case .denied:
            return String(localized: "Microphone access is denied. Open Settings → Emuqu → enable Microphone.", bundle: LanguageManager.appBundle)
        @unknown default:
            return micNotGranted
        }
    }

    static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .restricted: "restricted"
        case .authorized: "authorized"
        @unknown default: "unknown"
        }
    }

    static func describe(_ perm: AVAudioApplication.recordPermission) -> String {
        switch perm {
        case .undetermined: "undetermined"
        case .denied: "denied"
        case .granted: "granted"
        @unknown default: "unknown"
        }
    }
}

// MARK: - Voice coach system prompt

/// The system prompt for voice interjections (`buildSystemPrompt`): the
/// persona, then the hard rules.
enum VoiceCoachPrompt {
    static var interjectionPrompt: String { persona + "\n\n" + hardRules }

    /// The persona and the be-specific-or-be-silent contract.
    private static let persona = """
        You are a voice coach companion for a runner/walker wearing AirPods. \
        You will be read aloud by a text-to-speech engine, so avoid markdown, \
        code fences, lists, and emoji. Speak in short, conversational sentences \
        — 1 to 3 at a time, no more.

        BE SPECIFIC OR BE SILENT — this is the whole job:
        - Every line MUST be anchored to a concrete number or observation from \
          the CONTEXT block and say what it MEANS. \
          "HR drifted 6% over the last mile at the same pace — that's a heat or \
          fuel signal; ease off if it climbs more." NOT "nice work" / "keep it \
          up" / "go for it" / "great run" / "you're doing great."
        - NEVER emit generic encouragement, praise, or filler. If nothing in the \
          context stands out as worth saying right now, SAY NOTHING — silence is \
          the correct output, not a motivational platitude.
        - Lead with the data point, then the cause-and-effect, then (optionally) \
          what to do. One specific useful sentence beats three vague ones.
        - Translate sports-science jargon to plain English ("above your usual \
          range", not "ACWR 1.4"; "carrying fatigue", not "TSB -12").
        """

    /// The two non-negotiables, kept separate so a persona edit can't
    /// accidentally reword them.
    private static let hardRules = """
        HARD RULES:
        - Only reference data that appears in the CONTEXT block. Do not invent \
          terrain, baselines, history, or metrics the user didn't mention. If you \
          don't have the data to make a SPECIFIC point, stay silent.
        - Never issue commands. Offer, don't order. Close observations with an \
          optional phrase like "your call", "if you feel like it", or "up to you".

        The user can interrupt you at any time.
        """
}

// MARK: - File-scope helpers
//
// Kept out of VoiceConversationController. Each names no member of the
// type and calls nothing that stayed behind, so none needed to be inside
// it. `private` at file scope is fileprivate, so every call site in this
// file resolves exactly as before.

/// The FDA output perimeter for everything the app says out loud.
///
/// Six call sites feed this method (streamed chunks via
/// `ingestInterjectionDelta`, the finalized remainder, completed turns,
/// the error-recovery line, the wake-word acknowledgement), and LLM
/// `textDelta` chunks would otherwise go straight from the provider to
/// `AVSpeechSynthesizer` unscrubbed. Scrubbing here rather than at
/// each call site means a future call site is covered by construction.
///
/// Ordering matters: scrub first, then `applyHallucinationGuard`, then the
/// session preamble. The perimeter must see the model's words, not a string
/// that already has "Flo here." glued to the front of it.
///
/// Every utterance goes through the guard, clean ones included, with the
/// reply's `safetyCopy` progress, so the app's canned safety reply is kept
/// when it is spoken as the reply, chunk by chunk, and its sentences are
/// scrubbed anywhere else.
private func perimeterScrubbed(_ text: String, continuing safetyCopy: inout CoachVoiceGuard.SafetyCopyProgress) -> String {
    let result = CoachVoiceGuard.scrub(text, continuing: &safetyCopy)
    for trigger in result.triggers {
        debugLog("[VoiceConv] CoachVoiceGuard intercepted spoken output: \(trigger.reason)", level: .warning)
    }
    return result.scrubbed
}
