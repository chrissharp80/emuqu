import AudioToolbox
import AVFoundation
import Combine
import Foundation
import Speech
import UIKit

// MARK: - Voice Conversation Controller
//
// Owns the STT → typed-chat-LLM → streaming-TTS loop for hands-free use
// during a workout.
//
// Flow:
//   user taps Talk → listening starts
//   user speaks; SFSpeechRecognizer transcribes with on-device recognition
//   on pause (VAD) or explicit button → transcript goes to the active AIProvider
//   provider streams tokens; we chunk them at sentence boundaries and hand
//   utterances to the speech output (`SpeechPlaybackSink`), which renders them
//   into the voice engine so the reply plays out as it arrives
//   user can tap Interrupt, or speak over the reply (barge-in), to kill the
//   current TTS and jump back to listening mid-reply
//
// Trigger preemption:
//   WorkoutVoiceCoach routes spoken-tier events through `handleTrigger(_:)`.
//   A routine one waits in a queue while the user is speaking, a reply is
//   being generated or played, or another trigger is playing; an urgent one
//   (or a routine one when nothing is busy) stops whatever the conversation
//   is doing, speaks the alert line, and then drops back to the state we
//   were in before (usually idle).
//
// Conversation scope:
//   - Separate from the main AI tab's chat history (ephemeral per workout)
//   - Reuses the user's currently-selected provider + model from ProviderRegistry
//   - System prompt carries the "real data only, always optional" contract plus
//     a fact-sheet snapshot the controller's consumer provides on each turn
// The controller is `@MainActor`-isolated. The observed properties are
// only mutated from MainActor methods; the AV / Speech / NotificationCenter
// delegate callbacks are `nonisolated` and hop back via `Task { @MainActor
// in ... }`. The class-level annotation makes that contract explicit so
// Swift 6 strict-concurrency can verify it instead of relying on a reader
// to spot the @MainActor-on-every-method pattern.
@Observable
@MainActor
final class VoiceConversationController: NSObject, AVSpeechSynthesizerDelegate {
    /// Every service the conversation and its audio pipeline read.
    let services: VoiceServices

    init(services: VoiceServices) {
        self.services = services
        super.init()
    }

    /// Typed errors for the speech-recognition / audio-engine startup
    /// path, rather than stringly-typed `NSError(domain:code:)` values
    /// that are hard to discriminate at the call site.
    /// `localizedDescription` carries the user-facing copy so callers that
    /// surface `error.localizedDescription` keep working unchanged.
    enum VoiceError: LocalizedError {
        /// Speech recognizer couldn't be constructed for the current locale.
        case recognizerUnavailable
        /// Recognizer exists but reports `isAvailable == false` — typically a
        /// temporary system-side throttle.
        case recognizerNotAvailable
        /// `AVAudioSession.setActive(true)` threw (another app holds the
        /// session, system alarm active, focus mode override). The
        /// associated value is the underlying error's localizedDescription
        /// so the user-facing copy stays informative.
        case audioSessionUnavailable(reason: String)
        /// `AVAudioEngine.inputNode.outputFormat(forBus:)` returned a zero
        /// sample rate or zero channels — happens when another app is holding
        /// the mic. Surfaced loudly because installTap on this format would
        /// crash with an uncatchable Obj-C exception.
        case audioInputUnusable(sampleRate: Double, channelCount: Int)

        var errorDescription: String? {
            switch self {
            case .recognizerUnavailable:
                return String(localized: "Speech recognizer not created (locale unsupported?)", bundle: LanguageManager.appBundle)
            case .recognizerNotAvailable:
                return String(localized: "Speech recognition isn't available right now (try again in a moment).", bundle: LanguageManager.appBundle)
            case .audioSessionUnavailable(let reason):
                return String(localized: "Audio session unavailable (\(reason)). Try again in a moment.", bundle: LanguageManager.appBundle)
            case .audioInputUnusable(let sampleRate, let channelCount):
                return String(localized: "Audio input has no usable format (\(sampleRate.isFinite ? Int(sampleRate) : 0) Hz, \(channelCount) ch) — is another app holding the mic?", bundle: LanguageManager.appBundle)
            }
        }
    }

    // MARK: State

    enum State: Equatable {
        case idle
        case starting   // sheet just opened, audio + permissions warming up
        case listening
        case speaking
        case triggerSpeaking

        /// Compact label suitable for the Watch's status pill. Keep
        /// stable strings — `WatchSessionManager.voiceChatStateLabel`
        /// switches on them.
        var watchLabel: String {
            switch self {
            case .idle: return "idle"
            case .starting: return "starting"
            case .listening: return "listening"
            case .speaking: return "speaking"
            case .triggerSpeaking: return "alert"
            }
        }
    }

    var state: State = .idle {
        didSet {
            // Mirror voice-chat state changes to the Watch
            // so the wrist UI clears its "Starting…" overlay the moment
            // iOS actually transitions to listening / speaking. The
            // Watch already knows iOS *received* the tap (replyHandler
            // confirms) but only this push shows what happens next
            // (barge-in, "thinking"). Throttling isn't needed; state
            // transitions are infrequent (a few per minute at most).
            guard state != oldValue else { return }
            services.watchConnectivityBridge.pushVoiceChatState(state.watchLabel)
        }
    }
    /// Partial live transcription as the user speaks (empty when not listening).
    var partialTranscript: String = ""
    /// The assistant's most recent response text — streams in as the LLM responds.
    var currentResponseText: String = ""
    /// Surfaced to the UI when the mic permission or speech authorization is denied.
    var permissionError: String?
    /// The last AI coaching line spoken during a workout, as it was spoken
    /// (after the output scrub). Interjections never enter the chat, so this
    /// is what the chat's "Report last spoken coaching" item quotes. Kept in
    /// memory only.
    var lastInterjectionText: String?
    /// The data the running coaching interjection was given: its prompt and
    /// the live workout context. A sentence of the line that states a number
    /// these do not hold is left unsaid (`groundedCoachLine`).
    var interjectionGroundingSources: [String] = []

    /// Has this voice session played the "Flo here. <Model>."
    /// identification yet? The first of Flo's spoken replies per session
    /// gets the preamble so the user hears which AI is speaking; later
    /// ones drop it. Scripted trigger lines never carry it. Reset to false
    /// on `start()`.
    var hasAnnouncedSubsystem = false

    /// Capture: engine, recogniser, voice-activity detection.
    var audio: VoiceAudioPipeline {
        VoiceAudioPipeline(controller: self)
    }

    func beginUserTurn() { audio.beginUserTurn() }
    func finalizeUserTurn() { audio.finalizeUserTurn() }

    /// Pure RMS over a buffer — no controller state. Kept reachable here for
    /// `VoiceAudioMeasurementTests`.
    static func rms(of buffer: AVAudioPCMBuffer) -> Float? { VoiceAudioPipeline.rms(of: buffer) }

    // The rest of the capture surface, reached by `+Speech` and `+Control`.
    func configureAudioSessionForConversation() throws { try audio.configureAudioSessionForConversation() }
    func installInterruptionObserver() { audio.installInterruptionObserver() }
    func removeInterruptionObserver() { audio.removeInterruptionObserver() }
    func teardownAudioPipeline() { audio.teardownAudioPipeline() }
    func startFreshRecognitionTask() { audio.startFreshRecognitionTask() }
    func cancelLLM() { audio.cancelLLM() }

    // MARK: Config hooks — set by the consumer

    /// Provides a current factual context snapshot to send with a coach
    /// interjection, as a provider with the given sharing may be given it
    /// (`WorkoutAIContext.limited(to:heartRate:distance:profile:)`). Return nil to skip
    /// context injection.
    var contextSnapshotProvider: ((HealthDataSharing) -> String?)?

    /// STT provider selected at session start. Captured
    /// at the start of the listening session so toggling the
    /// preference mid-conversation doesn't half-flip the pipeline
    /// (which would mix Apple and WhisperKit transcripts and confuse
    /// the user). Read by the audio tap (route buffers) and by
    /// `finalizeUserTurn` (which transcript to use). Set in `start()`.
    var useWhisperKitForCurrentSession: Bool = false

    /// Rate-limited stamp for the last recognition-task restart. Without this
    /// a persistent error like 1110 "no speech" would loop: task starts,
    /// errors immediately, we restart, errors immediately, forever.
    var lastRecognitionRestartAt: Date?
    /// Minimum gap between automatic recognition restarts. Short enough that
    /// the user's next utterance lands on a live task, long enough to avoid
    /// tight loops.
    let recognitionRestartCooldownSec: Double = 1.5

    // MARK: Internal

    /// Lazy to defer `AVSpeechSynthesizer` cold init until the first
    /// time the controller actually needs to speak. First init triggers
    /// AVFoundation to prep its audio graph (~50-150 ms on the main
    /// thread); eagerly allocating it at controller construction blocks
    /// the AI chat tab's text field availability at startup. Since we
    /// rarely need the synthesiser before the user's first voice
    /// interaction, lazy-ing it off the critical path is free. The delegate
    /// is wired here, on first use, so constructing the controller doesn't
    /// build the synthesizer.
    @ObservationIgnored lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()
    /// Where every line the conversation speaks goes: into the voice engine
    /// while a session runs, else straight to the synthesizer. Settable so a
    /// test can put a double in before first use.
    @ObservationIgnored lazy var speechOutput: any SpeechOutput = {
        let sink = SpeechPlaybackSink(synthesizer: synthesizer)
        sink.observer = self
        return sink
    }()
    /// The audio-session claim of each coach line, and an AI line's scripted fallback.
    @ObservationIgnored lazy var coachCue = CoachCueSpeech(output: speechOutput) { [services] in services.backgroundAudioManager }
    /// The conversation's voice (`ConversationVoicePicker`), looked up off
    /// the main actor at each voice start (`refreshLanguageForSession`). Nil
    /// until the first lookup lands, when the system default voice speaks.
    /// Stored properties have to be in the class body, not the extension.
    @ObservationIgnored var bestVoice: AVSpeechSynthesisVoice?
    /// The language `bestVoice` was last asked for, so a lookup that lands
    /// after a newer one was started is dropped.
    @ObservationIgnored var bestVoiceLanguage = ""
    @ObservationIgnored var recognizer: SFSpeechRecognizer?
    /// Lazy for the same reason as `synthesizer` — `AVAudioEngine()`'s
    /// init does IOKit work that can stall main for 50-200 ms. The
    /// engine isn't used until the user taps the mic button to start
    /// dictation; defer creation to then.
    @ObservationIgnored lazy var audioEngine = AVAudioEngine()
    /// Where the session's engine is in its life (`buildSessionEngine`).
    @ObservationIgnored var enginePhase: VoiceEnginePhase = .stopped
    /// Whether the last engine build left voice processing on.
    @ObservationIgnored var voiceProcessingOn = false

    /// Whether the reply's audio is taken out of the microphone signal: the
    /// engine runs with voice processing on and every line plays through it
    /// (`SpeechOutput.playsThroughEngine`). While false, the transcript echo
    /// guards run (`VoiceEchoHeuristics`) and each turn rebuilds the engine
    /// (`VoiceAudioPipeline.beginUserTurn`).
    var echoCancelled: Bool {
        enginePhase == .running && voiceProcessingOn && speechOutput.playsThroughEngine
    }
    /// The engine's configuration-change observer, kept to remove on teardown.
    @ObservationIgnored var engineConfigurationObserver: NSObjectProtocol?
    @ObservationIgnored var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored var recognitionTask: SFSpeechRecognitionTask?
    /// Bumped by each `startFreshRecognitionTask`; a recognition callback
    /// carries the value its task started with, so callbacks from a task
    /// that was since replaced are ignored.
    @ObservationIgnored var recognitionTaskGeneration = 0
    /// The recognition task whose audio a finalized turn ended
    /// (`endAudio()`), while the turn waits for its final result; nil
    /// otherwise. Its callbacks go to `finalResultLatch`.
    @ObservationIgnored var finalizingGeneration: Int?
    /// Where the finalizing task's final result goes.
    @ObservationIgnored var finalResultLatch: RecognitionResultLatch?
    @ObservationIgnored var llmTask: Task<Void, Never>?
    /// The WhisperKit transcription of the turn just finalized, owned here so
    /// `stop()` cancels it.
    @ObservationIgnored var transcriptionTask: Task<Void, Never>?
    /// Bumped by each new user turn (`beginUserTurn`) and by `stop()`. Work
    /// that awaits on a turn's behalf carries the value the turn started
    /// with, and drops its result once that turn is over: a transcription
    /// finishing after End, or after End and a fresh start, never reaches the
    /// new session's transcript or the chat.
    @ObservationIgnored var userTurnGeneration = 0
    /// Buffers streaming LLM text and emits complete sentences ready for TTS.
    /// A separate type so the sentence-chunking + markdown-
    /// stripping logic can be tested in isolation.
    let textChunker = SpokenTextChunker()
    /// Shared chat view model — voice turns land in the same conversation as
    /// typed turns, use the user's selected provider, same system prompt,
    /// same history. The voice controller is a pipe, not a parallel AI.
    /// Computed property (not stored) so the @MainActor-isolated `.shared`
    /// is only accessed from the @MainActor methods that read it.
    @MainActor
    var assistantViewModel: AssistantViewModel { services.assistantViewModel }
    /// Observation handles watching the view model's streaming response.
    var assistantObservers: [ObservationHandle] = []

    /// An `ObservationHandle` keeps its loop armed until cancelled — releasing
    /// it does not stop it, unlike a Combine cancellable.
    func cancelAssistantObservers() {
        assistantObservers.forEach { $0.cancel() }
        assistantObservers.removeAll()
    }
    /// Monotonic identifier for each "speak the AI's response" cycle.
    /// `observeAssistantStreaming()` snapshots the value when it sets up
    /// its observation handlers; `stopAnyOngoingSpeech()` and
    /// `finishResponseFromAssistant()` bump it. The handlers check the
    /// snapshotted value before pushing into TTS — observation callbacks
    /// already in flight when stop fires no-op instead of
    /// queueing one last utterance after the user thought they'd
    /// silenced everything. Closes the "AI keeps talking after Stop"
    /// race the user kept reporting.
    var responseSpeakGeneration: Int = 0
    /// Index into `assistantViewModel.turns` of the assistant turn currently
    /// being streamed (set after calling `send(text:)`).
    var activeAssistantIndex: Int?
    /// The app's confirmation question being spoken, and the reply it was
    /// shown under, until its line ends (`confirmationLineEnded`). Holding
    /// the utterance keeps its identity from being reused by a later line.
    @ObservationIgnored var spokenConfirmation: (utterance: AVSpeechUtterance, turnID: UUID)?
    /// Character count of the active assistant turn the last time we fed TTS,
    /// used to slice out the delta as new tokens arrive.
    var spokenCharCursor: Int = 0
    /// Saved state to restore after a trigger preemption.
    var preemptedState: State?

    /// Coach triggers waiting for the current answer to finish
    /// (`VoiceTriggerQueue`).
    var pendingTriggers = VoiceTriggerQueue()

    /// Drops the scripted trigger lines still waiting in the queue — the
    /// workout coach's mute, so nothing it handed over before the tap plays
    /// after it. Queued AI prompts (the workout start readout, the
    /// post-workout summary) stay.
    func discardPendingSpokenTriggers() { pendingTriggers.discardSpokenLines() }
    @ObservationIgnored var silenceTimer: Timer?
    /// When speech audio last began playing after a quiet moment (the speech
    /// output's idle → playing transition), so barge-in waits out its grace
    /// period from the audio itself, not from the reply's dispatch.
    var ttsStartedAt: Date?
    /// Diagnostic: logged once when the mic actually delivers non-silent audio.
    var bufferLoggedNonSilent = false
    /// Buffers received by the mic tap since the most recent recognition
    /// task started. If this stays 0, the tap isn't firing (audio route
    /// broken / engine stopped). If it grows but `peakRMSSinceTaskStart`
    /// stays near 0, the mic is hearing silence (user too far, wrong route).
    /// If it grows WITH real peak energy but the recogniser still fires
    /// 1110, the user's voice isn't being recognised as speech (accent,
    /// noise masking, on-device model not downloaded).
    var buffersSinceTaskStart: Int = 0
    var peakRMSSinceTaskStart: Float = 0
    var lastBufferRMS: Float = 0
    /// Diagnostic: counts tap invocations so we can confirm the engine is
    /// pushing buffers even if they're silent.
    var bufferTickCount = 0

    // MARK: - Voice activity detection (RMS-based)
    //
    // Transcript growth is unreliable: on-device speech recognition turns
    // background noise (wind, gnats, footsteps) into spurious words, so a
    // turn would never end. Instead we drive end-of-turn detection from raw
    // audio RMS — the actual loudness of the mic input. Quiet = silent =
    // finalise; loud above a threshold = voice = keep going.
    //
    // Thresholds chosen per Apple/community guidance:
    //   • -40 dBFS (~0.012 linear) sits between ambient room noise (-50 dBFS)
    //     and conversational speech (-25 to -10 dBFS) — picks up voice
    //     reliably without latching onto AC hum or distant traffic.
    //   • 200 ms minimum sustained voice keeps a single cough or door-slam
    //     from triggering a turn finalize on its own.
    //   • 1.2 s end-of-turn silence is the chat sweet-spot — long enough to
    //     allow brief mid-sentence pauses, short enough to feel responsive.
    let voiceRMSThreshold: Float = 0.012
    /// 1.2s — long enough for natural mid-sentence pauses ("um, well…
    /// I think…") without committing prematurely. Production voice apps
    /// use ~1.0–1.5s for chat-style; faster reads as "cutting you off".
    let endOfTurnSilenceSec: Double = 1.2
    let minVoiceForTurnSec: Double = 0.2
    /// Backup commit trigger: if transcript content hasn't grown in this many
    /// seconds, commit anyway. Set well above the silence threshold so it only
    /// fires when the recogniser has truly stopped picking up words (not just
    /// during a thoughtful pause).
    let stalledTranscriptCommitSec: Double = 3.0
    let stalledTranscriptMinChars: Int = 4
    /// Hard cap on how long a single user turn can stay open. SFSpeechRecognizer
    /// can silently stall in sustained noise (recognizer buffers fill, no
    /// partials emit). Without a cap the turn never commits. At
    /// 30s force-finalize whatever transcript exists; if it's empty, send a
    /// signal turn so the user gets a "I didn't catch that" response rather
    /// than silent swallow.
    let maxTurnDurationSec: Double = 30.0
    /// When the current user turn started (listening state entered).
    var turnStartedAt: Date?

    /// Empty-transcript re-arm cap. After the max-turn watchdog finalizes
    /// with an empty transcript, we re-arm and let the user try again. But
    /// if the mic is genuinely dead (audio engine running but tap isn't
    /// delivering buffers — seen during a Watch HKWorkoutSession
    /// conflict) the re-arm path with no
    /// `turnStartedAt` reset re-fires the same 30s-elapsed condition every
    /// 200ms forever, hundreds of cycles per second, eventually crashing
    /// AVFAudio. Capped in `emptyTranscriptGiveUpMessage`: 3 re-arms with
    /// no audio buffers, or 6 with buffers the recogniser can't decode; after
    /// that voice tears down so the user gets a clear "couldn't hear you"
    /// instead of a runaway loop.
    var consecutiveEmptyReArms: Int = 0

    /// First-partial watchdog. `SFSpeechRecognizer` can hang silently
    /// (audio routing change, resource pressure, no error emitted) —
    /// if no partial ever arrives but the tap is seeing voice-like
    /// RMS, restart the recognition task once.
    let firstPartialTimeoutSec: Double = 5.0
    /// Number of recognition-task restarts triggered by the first-
    /// partial watchdog within the current listening turn. Capped at
    /// 1 so a genuinely stuck recognizer can't burn cycles. After the
    /// cap, the watchdog logs and falls through to the 30s max-turn
    /// timeout.
    var firstPartialRestartsThisTurn: Int = 0

    /// Bumped each time the transcript's character count grows.
    var lastTranscriptGrowthAt: Date?
    var lastTranscriptLength: Int = 0
    /// Most recent moment RMS exceeded the voice threshold.
    var lastVoiceDetectedAt: Date?
    /// Cumulative time the user has been "actively speaking" this turn.
    /// Prevents finalising a turn from a single noise blip.
    var totalVoiceSecondsThisTurn: Double = 0
    /// Most recent buffer's wall-clock arrival time, for accumulating duration.
    var lastBufferAt: Date?

    // MARK: - Barge-in detection (hands-free interrupt)
    //
    // While the AI is speaking we keep the mic + recognizer running so the
    // user can interrupt by speaking ("never mind", "stop", or just talking
    // over the response). Voice processing takes the reply's own audio out of
    // the mic signal; gnats, wind and passing cars still need several gates
    // to agree: high RMS + sustained duration + word content.
    /// RMS bar for barge-in. Set just above ambient so normal speaking volume
    /// over AirPods crosses it. Phone-speaker mode may need this raised to
    /// avoid AI's own audio retriggering interrupt (a future tunable).
    let bargeInRMSThreshold: Float = 0.018
    /// Continuous voice duration above the threshold required to trigger.
    /// Short enough to catch one-word interrupts ("stop", "no").
    let bargeInSustainedSec: Double = 0.3
    /// Min NEW recognized words (in the user's locale) during the speaking
    /// window before barge-in can fire. The RMS gate alone trips on
    /// wind, passing cars, and footsteps — sustained loud audio that isn't
    /// speech. Requiring 2+ transcribed words means SFSpeechRecognizer had
    /// to successfully decode language, which noise can't fake. If the user
    /// really wants to interrupt, they just have to say two words ("stop
    /// talking", "hey wait", "never mind") — which they were going to do
    /// anyway.
    let bargeInMinNewWords: Int = 2
    /// When we last saw RMS BELOW the barge-in threshold (for "sustained" math).
    var lastSubBargeInRMSAt: Date?
    /// Transcript char count when state entered .speaking. Barge-in only
    /// considers content past this baseline.
    var bargeInBaselineLength: Int = 0
    /// Transcript WORD count when state entered .speaking — paired with the
    /// char baseline. Noise doesn't produce word-count deltas; only decoded
    /// speech does.
    var bargeInBaselineWordCount: Int = 0
    /// When TTS started — gives a 600ms grace period so the very first words
    /// of the AI's response don't trigger interrupt before the user could
    /// realistically have decided to speak.
    var bargeInGracePeriodSec: Double = 0.6

    // MARK: - Background survival
    //
    // Chat needs to keep running when the screen locks — during a walk the
    // user doesn't want to babysit the phone. Two mechanisms combine:
    //   1) `audio` UIBackgroundMode + `.playAndRecord` session — Apple-supported
    //      path for foreground audio to continue into background.
    //   2) Audio-session interruption handling — phone calls, alarms, and Siri
    //      can yank the session out from under us; `interruptionObserver`
    //      ends the conversation when the interruption begins (no `.ended`
    //      is promised), so the user re-taps to resume rather than voice
    //      sitting dead or silently reopening the mic.
    // Voice chat never begins a BackgroundAudioManager cue; only spoken
    // workout cues do (`coachCue` for the coach lines it speaks), and each
    // releases its own hold when its line finishes or is stopped.

    /// NotificationCenter observer for AVAudioSession interruptions.
    /// Retained so we can remove it on stop().
    @ObservationIgnored var interruptionObserver: NSObjectProtocol?

    /// Post-first-frame recognizer construction. Construction does no audio
    /// or speech work: the synthesizer is built on first use, and the
    /// recognizer's locale-table loading waits for this call so it can't
    /// show up on the synchronous launch path. A tap on the mic before it
    /// lands surfaces `VoiceError.recognizerUnavailable` instead of crashing.
    /// Skipped entirely when `enableVoiceMode` is false. Idempotent — second call
    /// is a no-op once `recognizer` is non-nil.
    @MainActor
    func boot() {
        guard recognizer == nil else { return }
        guard UserSettings.performanceFlag(.enableVoiceMode) else { return }
        recognizer = Self.makeRecognizer(locale: recognizerLocale())
    }

    /// Called at each voice start so a change to "Always respond in
    /// English" applies to the next session, not the next launch: re-picks
    /// the TTS voice and rebuilds the recognizer when its locale no longer
    /// matches. Voice mode switched off since launch drops the recognizer,
    /// so the setting takes effect at the next session too.
    @MainActor
    func refreshLanguageForSession() {
        refreshVoices()
        guard UserSettings.performanceFlag(.enableVoiceMode) else {
            recognizer = nil
            return
        }
        let target = recognizerLocale()
        guard recognizer?.locale.identifier != target.identifier else { return }
        recognizer = Self.makeRecognizer(locale: target)
    }

    /// Looks the conversation voice up off the main actor: enumerating the
    /// installed voices IPCs into the speech service, which can block for
    /// seconds while it starts. Also warms the app-language voice that
    /// scripted lines use (`WorkoutVoiceCoach.appLanguageVoice`, which only
    /// reads that cache), so an in-app language change is cached before the
    /// session's first coach line or recovery line.
    @MainActor
    private func refreshVoices() {
        let language = ConversationVoicePicker.preferredLanguage(forceEnglish: services.settingsManager.settings.forceAIEnglish)
        bestVoiceLanguage = language
        WorkoutStartCue.prewarm(forLanguage: LanguageManager.appLocale.language.languageCode?.identifier ?? "en")
        Task { [weak self] in
            let voice = await Task.detached(priority: .userInitiated) {
                ConversationVoicePicker.bestVoice(for: language)
            }.value
            guard let self, self.bestVoiceLanguage == language else { return }
            self.bestVoice = voice
        }
    }

    /// Speech recognition follows the app's selected language. The
    /// `forceAIEnglish` setting overrides it, so a user with the app in
    /// Japanese can speak English to the AI when they've opted into
    /// English-only AI responses.
    @MainActor
    private func recognizerLocale() -> Locale {
        services.settingsManager.settings.forceAIEnglish
            ? Locale(identifier: "en-US") : LanguageManager.appLocale
    }

    private static func makeRecognizer(locale: Locale) -> SFSpeechRecognizer? {
        SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }
}

/// Coach triggers queued behind the conversation. If every threshold /
/// mile-marker / decoupling alert preempted the in-flight LLM stream + TTS, a
/// user mid-question would get their answer cut off and the trigger would
/// speak instead — perceived as the chat "dying." So triggers enqueue when
/// the AI is busy and drain when the current response finishes (synth + LLM
/// both idle), so the user's answer always completes before the coaching
/// alert plays. When the AI is idle, triggers fire immediately.
///
/// A route line (a turn alert or a post-turn split) is about where the user
/// is now: a newer one replaces any still queued, and one queued longer than
/// `routeLineMaxAge` is dropped rather than played after the turn has passed.
struct VoiceTriggerQueue {
    enum Trigger {
        /// `.spoken` tier — message is the literal phrase to TTS.
        case spokenLiteral(String)
        /// A PROMPT for the model, whose reply is spoken (an interval call,
        /// the post-workout summary), and the scripted line said instead
        /// when the reply fails or is empty (`CoachCueSpeech.fallback`).
        case aiPrompt(CoachPrompt, fallback: String?)
    }

    private struct Entry {
        let trigger: Trigger
        let isRouteLine: Bool
        let queuedAt: Date

        var isScriptedLine: Bool {
            if case .spokenLiteral = trigger { return true }
            return false
        }
    }

    /// If the user holds a long chat turn while triggers fire faster than
    /// they can drain, the queue would grow unbounded — each entry holds a
    /// full prompt string. Past this the oldest scripted lines are dropped
    /// first: by the time we drain, anything more than ~8 alerts old is
    /// stale anyway, while a queued AI prompt is the only copy of its call.
    static let capacity = 8

    /// How long a route line may wait before it no longer describes where
    /// the user is: at running pace, "in 60 meters" is the turn itself
    /// about 15 s later.
    static let routeLineMaxAge: TimeInterval = 10

    private var items: [Entry] = []

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    /// Appends `trigger` (replacing any queued route line when it is one),
    /// then drops entries over `capacity`, the oldest scripted line first and
    /// the oldest AI prompt only when nothing else is left; returns how many
    /// were dropped, replaced route lines included.
    mutating func enqueue(_ trigger: Trigger, isRouteLine: Bool = false, now: Date = Date()) -> Int {
        let before = items.count
        if isRouteLine { items.removeAll { $0.isRouteLine } }
        var dropped = before - items.count
        items.append(Entry(trigger: trigger, isRouteLine: isRouteLine, queuedAt: now))
        while items.count > Self.capacity {
            items.remove(at: items.firstIndex(where: { $0.isScriptedLine }) ?? 0)
            dropped += 1
        }
        return dropped
    }

    /// The oldest trigger still worth saying, removed; route lines that
    /// waited past `routeLineMaxAge` are dropped on the way. Nil when none
    /// is left.
    mutating func popFirst(now: Date = Date()) -> Trigger? {
        items.removeAll { $0.isRouteLine && now.timeIntervalSince($0.queuedAt) > Self.routeLineMaxAge }
        return items.isEmpty ? nil : items.removeFirst().trigger
    }

    mutating func removeAll() { items.removeAll() }

    /// Removes every `.spokenLiteral`; queued AI prompts stay.
    mutating func discardSpokenLines() {
        items.removeAll { $0.isScriptedLine }
    }
}
