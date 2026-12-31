import AudioToolbox
import AVFoundation
import Foundation
import os

/// The "recording has started" cue and the compact-voice cache the spoken
/// cues share. The haptic is `HapticCuePlayer`'s and the speech
/// `StartCueSpeaker`'s; this type holds no synthesizer.
///
/// Three layers, in priority order, so the user knows recording has begun
/// even with the phone already locked:
///   1. The confirmation haptic (felt in silent mode and through a pocket).
///   2. The system "Sent" chime (respects the ring/silent switch like any UI
///      sound).
///   3. The spoken "<Sport> started": AirPods users hear it confirm the tap.
/// Each is independent, so one misbehaving leaves the others.
enum WorkoutStartCue {
    static let startChimeSoundID: SystemSoundID = 1013  // system "Sent"

    /// Plays the haptic and the chime, and hands the spoken line to
    /// `speaker`, which says it on its own queue. The phrase and language are
    /// read here, on the main actor, so the speaker never hops back to it.
    ///
    /// The speech starts from a detached task: one inheriting the main actor
    /// would first wait for the main actor, which is busy mounting the
    /// recording screen; a detached task goes straight to the speaker's
    /// queue, and its body only awaits.
    @MainActor
    static func announceStart(sport: Sport, haptics: HapticCuePlayer, speaker: StartCueSpeaker) {
        haptics.play(.workoutStarted)
        AudioServicesPlaySystemSound(startChimeSoundID)
        // The app's language, not the phone's, for both words and voice: an
        // English "<sport> started" would be read by the phone's voice.
        let language = LanguageManager.appLocale.language.languageCode?.identifier ?? "en"
        let phrase = String(localized: "\(sport.localizedName) started", bundle: LanguageManager.appBundle)
        let requestedAt = Date()
        Task.detached(priority: .userInitiated) {
            await speaker.announce(phrase, language: language, requestedAt: requestedAt)
        }
    }

    /// The main-actor entry point: it only reads the cache and never
    /// enumerates, so it can't block its caller on the speech service. On a
    /// miss it starts `prewarm(forLanguage:)` for that language and returns
    /// nil (the caller's default voice). The launch prewarm fills the app
    /// language before the first cue, so a main-actor caller normally gets a
    /// hit; after an in-app language change the first line misses and the
    /// next one finds the new language cached.
    ///
    /// `lang` is a language code ("en", "de") or a BCP-47 tag ("en-US").
    static func cachedCompactVoiceIfReady(forLanguage lang: String) -> AVSpeechSynthesisVoice? {
        if let cached = _voiceCacheLookup(voiceCacheKey(lang)) { return cached }
        prewarm(forLanguage: lang)
        return nil
    }

    /// Returns a compact (`.default` quality) voice that is guaranteed to
    /// be bundled with iOS — never an enhanced/premium voice.
    ///
    /// `AVSpeechSynthesisVoice(language:)` returns the system's "preferred"
    /// voice for the language, which on iOS 17+ is frequently an enhanced
    /// (premium) voice. The FIRST `speak()` against an enhanced voice that
    /// hasn't been downloaded blocks the main thread synchronously while
    /// iOS pulls the voice file — up to a minute of total app unresponsiveness
    /// after Start, with every deferred Task (HR subscription, location
    /// tracking, pedometer, etc.) queued behind the announce Task.
    ///
    /// Compact voices have `quality == .default` and ship in the system
    /// image — they never download. Prefer one in the user's language;
    /// fall back to any compact English voice; final fallback to
    /// `AVSpeechSynthesisVoice(language:)` (which may still hang, but at
    /// that point we've exhausted local options).
    ///
    /// Cached, so `speechVoices()` runs ONCE per language per app launch.
    /// Enumerates on the calling thread when the language isn't cached yet,
    /// so call it off the main actor, on a queue that may block
    /// (`StartCueSpeaker`, `voiceLookupQueue`): the first enumeration has
    /// taken up to 791 ms in device logs.
    static func cachedCompactVoice(forLanguage lang: String) -> AVSpeechSynthesisVoice? {
        let key = voiceCacheKey(lang)
        if let cached = _voiceCacheLookup(key) { return cached }
        let voice = _enumerateCompactVoice(forLanguage: key)
        if let voice { _voiceCacheStore(key, voice) }
        return voice
    }

    /// Fill the voice cache for `lang` on `voiceLookupQueue`, so neither the
    /// first workout cue nor launch waits on the speech daemon, and no Swift
    /// concurrency thread blocks on it. A language already cached, or
    /// already being filled, starts nothing.
    static func prewarm(forLanguage lang: String) {
        let key = voiceCacheKey(lang)
        guard _voiceCacheLookup(key) == nil, _voicePrewarms.withLock({ $0.insert(key).inserted }) else { return }
        voiceLookupQueue.async {
            _ = cachedCompactVoice(forLanguage: key)
            _ = _voicePrewarms.withLock { $0.remove(key) }
        }
    }

    /// Voice languages are BCP-47 tags ("en-US"); a `Locale.identifier` uses
    /// an underscore ("en_US"). Normalise to the hyphen form so a prefix
    /// match and the cache key agree whichever form the caller passed.
    static func voiceCacheKey(_ lang: String) -> String {
        lang.replacingOccurrences(of: "_", with: "-")
    }

    /// The actual `speechVoices()` enumeration. It is a synchronous call into
    /// the speech service, so it runs on whatever thread calls it and callers
    /// keep it off the main actor and off Swift concurrency threads. Kept
    /// here so it has exactly ONE call site to instrument or replace.
    private static func _enumerateCompactVoice(forLanguage lang: String) -> AVSpeechSynthesisVoice? {
        let t0 = Date()
        let voices = AVSpeechSynthesisVoice.speechVoices()
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        debugLog("[VoiceCache] speechVoices() enumerated in \(ms)ms (count=\(voices.count), lang=\(lang))")
        if let preferred = voices.first(where: {
            $0.quality == .default && $0.language.hasPrefix(lang)
        }) {
            return preferred
        }
        if let englishFallback = voices.first(where: {
            $0.quality == .default && $0.language.hasPrefix("en")
        }) {
            return englishFallback
        }
        return AVSpeechSynthesisVoice(language: lang)
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }
}

// MARK: - Voice cache

/// Lock-protected cache for compact-voice lookups. Lives at file scope (not
/// inside the extension) so both the sync and async accessors can read/write
/// without main-actor hopping just to touch the dictionary. The voices
/// themselves are immutable; reusing the same instance is safe.
///
/// the dictionary lives inside the lock (`uncheckedState`, since
/// `AVSpeechSynthesisVoice` is not marked Sendable) instead of beside it as a
/// `nonisolated(unsafe)` global, so there is no unguarded path to it.
private let _voiceCache = OSAllocatedUnfairLock<[String: AVSpeechSynthesisVoice]>(uncheckedState: [:])

private func _voiceCacheLookup(_ key: String) -> AVSpeechSynthesisVoice? {
    _voiceCache.withLockUnchecked { $0[key] }
}

private func _voiceCacheStore(_ key: String, _ value: AVSpeechSynthesisVoice) {
    _voiceCache.withLockUnchecked { $0[key] = value }
}

/// Where a prewarm enumerates voices: `speechVoices()` is a synchronous call
/// into the speech service that has taken up to 791 ms, so it runs on a queue
/// of its own, not on a Swift concurrency thread.
private let voiceLookupQueue = DispatchQueue(label: "com.emuqu.voice-lookup", qos: .utility)

/// Cache keys a `prewarm(forLanguage:)` is enumerating right now, so repeated
/// misses for one language start one enumeration, not one per cue.
private let _voicePrewarms = OSAllocatedUnfairLock<Set<String>>(initialState: [])
