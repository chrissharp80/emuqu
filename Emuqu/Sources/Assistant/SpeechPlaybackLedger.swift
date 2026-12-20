import Foundation

/// The bookkeeping behind `SpeechPlaybackSink`, with no audio in it: which
/// utterances of the current playback generation are still being rendered
/// or played, and how many of their buffers the player has not yet played
/// back.
///
/// Every entry belongs to the current generation. `cancel()` moves to a new
/// generation and drops every entry, so a completion the player delivers
/// for a buffer it flushed (it calls back for those too, on stop) carries an
/// old generation and changes nothing, and nothing is left counting as
/// unplayed after a stop.
struct SpeechPlaybackLedger {
    /// One utterance being written: buffers scheduled and not yet played
    /// back, buffers scheduled in all, and whether the synthesizer has
    /// finished rendering it.
    struct Entry: Equatable {
        var pendingBuffers = 0
        var scheduledBuffers = 0
        var renderEnded = false
    }

    /// What the end of an utterance's rendering leaves to do.
    enum RenderEnd: Equatable {
        /// The utterance was not being written in this generation.
        case ignored
        /// Rendering produced no playable audio: nothing was scheduled.
        case producedNoAudio
        /// Its last buffer has already been played back.
        case playedBack
        /// Buffers are still waiting to be played back.
        case stillPlaying
    }

    private(set) var generation = 0
    private var entries: [ObjectIdentifier: Entry] = [:]

    /// True while any utterance of this generation is rendering or has a
    /// scheduled buffer not yet played back.
    var hasUnplayedAudio: Bool { !entries.isEmpty }

    /// True while a scheduled buffer has not yet been played back.
    var isPlaying: Bool { entries.values.contains { $0.pendingBuffers > 0 } }

    /// Whether `utterance` is being written in this generation.
    func isWriting(_ utterance: ObjectIdentifier) -> Bool { entries[utterance] != nil }

    /// Starts tracking `utterance`; returns the generation its callbacks carry.
    mutating func beginWrite(_ utterance: ObjectIdentifier) -> Int {
        entries[utterance] = Entry()
        return generation
    }

    /// A buffer of `utterance` was handed to the player. Returns true when it
    /// starts playback after a moment with nothing scheduled, false when audio
    /// was already playing or the callback is from an earlier generation.
    mutating func bufferScheduled(_ utterance: ObjectIdentifier, generation: Int) -> Bool {
        guard generation == self.generation, entries[utterance] != nil else { return false }
        let wasPlaying = isPlaying
        entries[utterance]?.pendingBuffers += 1
        entries[utterance]?.scheduledBuffers += 1
        return !wasPlaying
    }

    /// The player played back a buffer of `utterance`. Returns true when that
    /// was the utterance's last buffer and its rendering had ended.
    mutating func bufferPlayedBack(_ utterance: ObjectIdentifier, generation: Int) -> Bool {
        guard generation == self.generation, var entry = entries[utterance], entry.pendingBuffers > 0 else { return false }
        entry.pendingBuffers -= 1
        return settle(utterance, entry)
    }

    /// The synthesizer finished rendering `utterance` (its end signal, the
    /// first of a zero-length buffer or `didFinish`). A second end signal for
    /// the same utterance is ignored.
    mutating func renderEnded(_ utterance: ObjectIdentifier, generation: Int) -> RenderEnd {
        guard generation == self.generation, var entry = entries[utterance], !entry.renderEnded else { return .ignored }
        entry.renderEnded = true
        guard entry.scheduledBuffers > 0 else {
            entries[utterance] = nil
            return .producedNoAudio
        }
        return settle(utterance, entry) ? .playedBack : .stillPlaying
    }

    /// Ends the generation: every entry is dropped and later callbacks that
    /// carry the old generation are ignored.
    mutating func cancel() {
        generation += 1
        entries.removeAll()
    }

    /// Stores `entry`, or removes it once it is rendered and played back.
    private mutating func settle(_ utterance: ObjectIdentifier, _ entry: Entry) -> Bool {
        let isDone = entry.renderEnded && entry.pendingBuffers == 0
        entries[utterance] = isDone ? nil : entry
        return isDone
    }
}

/// When the voice engine has to be rebuilt after the engine reports a
/// configuration change (`AVAudioEngineConfigurationChange`).
enum VoiceEngineRewirePolicy {
    /// Only an engine this session finished building and that the change
    /// stopped. A change posted while the session itself builds the engine
    /// (`.building`) or after teardown (`.stopped`) is the session's own.
    static func shouldRewire(phase: VoiceEnginePhase, isRunning: Bool) -> Bool {
        phase == .running && !isRunning
    }
}

/// Where the voice session's audio engine is in its life: built once per
/// session (`VoiceAudioPipeline.buildSessionEngine`), not per turn.
enum VoiceEnginePhase: Equatable {
    case stopped
    case building
    case running
}
