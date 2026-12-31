import AVFoundation
import Foundation

/// Speaks the workout-start announcement ("Walk started").
///
/// One owner for the start cue's synthesizer: this actor, whose executor is
/// its own serial queue. The voice lookup and `speak` are synchronous calls
/// into the speech service (`speechVoices()` has taken up to 791 ms in device
/// logs), so they run on this queue: never on the main actor, where the
/// recording screen's first mount would delay the cue, and never on a Swift
/// concurrency thread, which must not block. The session activation runs on
/// `BackgroundAudioManager`'s own queue while this actor waits for it.
///
/// Apple documents no thread safety for `AVSpeechSynthesizer`, so it is
/// touched only here. Apple: "The system doesn't automatically retain the
/// speech synthesizer, so you need to manually retain it until speech
/// concludes"; this actor holds it for the app's life.
actor StartCueSpeaker {
    /// Past this, the spoken cue no longer marks the tap; the haptic and
    /// chime already did, so it is skipped rather than spoken late.
    static let staleAfterSeconds: TimeInterval = 0.8

    private let queue = DispatchSerialQueue(label: "com.emuqu.start-cue-speech", qos: .userInitiated)
    private let synthesizer: AVSpeechSynthesizer
    /// Ends the cue's hold on the audio session when the utterance finishes
    /// or is cancelled. A synthesizer holds its delegate weakly.
    private let releaser: CueAudioSessionReleaser
    private let audio: BackgroundAudioManager

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(audio: BackgroundAudioManager) {
        let synthesizer = AVSpeechSynthesizer()
        let releaser = CueAudioSessionReleaser()
        synthesizer.delegate = releaser
        self.synthesizer = synthesizer
        self.releaser = releaser
        self.audio = audio
    }

    /// Whether a cue requested `elapsed` seconds ago is still worth speaking.
    nonisolated static func isTimely(elapsed: TimeInterval) -> Bool {
        elapsed <= staleAfterSeconds
    }

    /// Speak `phrase` in `language`'s compact voice, holding the cue audio
    /// session for it. Skipped when the voice lookup or the session
    /// activation made it late, or the playback claim failed
    /// (`activateCue()` logs that).
    func announce(_ phrase: String, language: String, requestedAt: Date) async {
        let utterance = Self.utterance(phrase, voice: WorkoutStartCue.cachedCompactVoice(forLanguage: language))
        guard isTimely(since: requestedAt, after: "voice lookup") else { return }
        guard let token = await audio.activateCue() else { return }
        guard isTimely(since: requestedAt, after: "session activation") else {
            audio.endCue(token)
            return
        }
        speak(utterance, holding: token, requestedAt: requestedAt)
    }

    /// Queue `utterance`; its finish or cancel callback ends `token`'s hold.
    /// Speaks through the SafeObjC shim, which turns an Objective-C
    /// exception from the speech service into a logged failure.
    private func speak(_ utterance: AVSpeechUtterance, holding token: BackgroundAudioManager.CueToken, requestedAt: Date) {
        releaser.track(utterance, token: token, on: audio)
        var speakError: NSError?
        guard FRSafeSpeak(synthesizer, utterance, &speakError) else {
            releaser.release(utterance)
            debugLog("[StartCue] speak failed: \(speakError?.localizedDescription ?? "unknown error")", level: .warning)
            return
        }
        debugLog("[StartCue] spoken \(Self.milliseconds(since: requestedAt)) ms after the start")
    }

    private func isTimely(since requestedAt: Date, after step: String) -> Bool {
        guard Self.isTimely(elapsed: Date().timeIntervalSince(requestedAt)) else {
            debugLogExternal(
                "[StartCue] \(step) took \(Self.milliseconds(since: requestedAt)) ms — the spoken cue is skipped; the haptic and chime already played",
                cause: .os
            )
            return false
        }
        return true
    }

    private static func milliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }

    private static func utterance(_ phrase: String, voice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: phrase)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.voice = voice
        utterance.volume = 0.9
        return utterance
    }
}
