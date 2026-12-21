import AVFoundation
import Foundation

/// Speaks "Breathe in" and "Breathe out" in sync with the BreathingMandalaView's breath phase.
/// Uses AVSpeechSynthesizer for natural voice guidance.
@Observable
@MainActor
final class BreathingAudioManager: NSObject, AVSpeechSynthesizerDelegate {
    /// Whether the voice guide is on right now. Not persisted: the live
    /// view switches it off when it disappears, so a saved "on" could only
    /// come back after the app was killed mid-session — and then the pill
    /// would say "Voice on" while nothing speaks.
    ///
    /// A guide that cannot start is switched back off at once, so the toggle
    /// never shows a voice that stays silent; `startFailure` says why.
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled {
                isEnabled = start()
            } else {
                stop()
            }
        }
    }

    /// Why the voice guide last failed to start, as the line shown under the
    /// toggle; nil once it starts.
    private(set) var startFailure: String?

    /// Built on first use: `RecordView` constructs this manager as `@State`,
    /// and SwiftUI evaluates that initial value on every parent render, so
    /// `init` must not touch the synthesizer.
    @ObservationIgnored private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()

    /// Where the guide claims and releases the audio session, resolved when
    /// the guide starts or stops.
    @ObservationIgnored private let audioSession: @MainActor () -> AudioSessionCoordinator
    /// Activates and deactivates the session on its transition queue.
    @ObservationIgnored private let cueAudio: @MainActor () -> BackgroundAudioManager

    init(
        audioSession: @escaping @MainActor () -> AudioSessionCoordinator,
        cueAudio: @escaping @MainActor () -> BackgroundAudioManager
    ) {
        self.audioSession = audioSession
        self.cueAudio = cueAudio
        super.init()
    }

    /// A guide over the audio session coordinator and cue manager of `dependencies`.
    convenience init(dependencies: AppDependencies) {
        let (services, collection) = (dependencies.services, dependencies.collection)
        self.init(audioSession: { services.audioSessionCoordinator }, cueAudio: { collection.backgroundAudioManager })
    }

    // Phase tracking — detect transitions to trigger speech
    private var lastSpokenCue: BreathCue = .none
    private var isActive = false

    private enum BreathCue {
        case none, breatheIn, breatheOut
    }

    // MARK: - Phase Sync

    /// Called from BreathingMandalaView's timer (~60fps) to sync speech with visual
    func updatePhase(_ phase: Double) {
        guard isActive else { return }

        // Determine which cue should play based on breath phase
        // Phase 0→0.5 = inhale, 0.5→1.0 = exhale (matches mandala breathGuideText)
        let cue: BreathCue = phase < 0.5 ? .breatheIn : .breatheOut

        // Only speak when crossing a boundary
        if cue != lastSpokenCue {
            lastSpokenCue = cue
            speak(cue)
        }
    }

    // MARK: - Speech

    /// SafeObjC shim. Same audio-session-degraded NSException
    /// risk as the other speak() sites.
    private func speak(_ cue: BreathCue) {
        // Don't interrupt — if still speaking the previous cue, skip
        guard !synthesizer.isSpeaking else { return }
        let text: String
        switch cue {
        case .breatheIn: text = String(localized: "Breathe in", bundle: LanguageManager.appBundle)
        case .breatheOut: text = String(localized: "Breathe out", bundle: LanguageManager.appBundle)
        case .none: return
        }
        var speakErr: NSError?
        if !FRSafeSpeak(synthesizer, Self.breathUtterance(text), &speakErr) {
            debugLog("[BreathingAudio] speak failed: \(speakErr?.localizedDescription ?? "?")", level: .warning)
        }
    }

    /// Slightly slower, lower-pitched and quieter than the default voice —
    /// calmer for a breathing cue.
    private static func breathUtterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        utterance.pitchMultiplier = 0.9
        utterance.volume = 0.6
        utterance.postUtteranceDelay = 0
        // The app's language, not the phone's. A cache read only, so the
        // main actor never waits on the speech service: on a miss this cue
        // uses the default voice and the next finds the app language cached.
        utterance.voice = WorkoutVoiceCoach.appLanguageVoice()
        return utterance
    }

    // MARK: - Lifecycle

    /// The category goes through the coordinator, so a voice chat's or a
    /// workout cue's claim is never clobbered by the guide's. The session
    /// stays active while the voice guide is on, since it speaks every breath.
    /// It is activated on the cue manager's transition queue
    /// (`BackgroundAudioManager.activateForClaimant`), not here: after a phone
    /// call `setActive(true)` can block for many seconds, and on the main
    /// actor that froze the screen the toggle sits on.
    /// The voice is looked up off the main actor here, so the first cue
    /// normally finds it cached. When the playback category can't be claimed
    /// the guide does not start (logged, and kept in `startFailure`); the
    /// coordinator holds no claim for it. True once it started.
    private func start() -> Bool {
        WorkoutStartCue.prewarm(forLanguage: LanguageManager.appLocale.language.languageCode?.identifier ?? "en")
        do {
            try audioSession().claim(.breathingGuide, mode: .playback)
        } catch {
            debugLog("[BreathingAudio] Not started, claiming playback failed: \(error.localizedDescription)", level: .warning)
            let reason = error.localizedDescription
            startFailure = String(localized: "Audio session unavailable (\(reason)). Try again in a moment.", bundle: LanguageManager.appBundle)
            return false
        }
        startFailure = nil
        cueAudio().activateForClaimant { error in
            guard let error else { return }
            debugLog("[BreathingAudio] Audio session error: \(error.localizedDescription)")
        }

        isActive = true
        lastSpokenCue = .none
        debugLog("[BreathingAudio] Started (voice)")
        return true
    }

    private func stop() {
        isActive = false
        _ = FRSafeStopSpeaking(synthesizer, .immediate, nil)
        lastSpokenCue = .none

        // Releasing the claim drops `.duckOthers`. The session is deactivated
        // only when nothing else (voice chat, a workout cue) holds it, decided
        // on the cue manager's transition queue: checked here on the main
        // actor, a workout cue activating the session in between would be cut off.
        audioSession().release(.breathingGuide)
        cueAudio().deactivateIfIdle { error in
            guard let error else { return }
            debugLog("[BreathingAudio] Failed to deactivate audio session: \(error)")
        }

        debugLog("[BreathingAudio] Stopped")
    }

    // No `deinit`: the only owner is `RecordView`'s `@State`, which lives for
    // the app's lifetime, and a nonisolated `deinit` cannot touch the
    // synthesizer anyway. `isEnabled = false` is the teardown path.
}
