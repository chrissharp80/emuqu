import Foundation

/// Getting the user's voice into text: the audio engine and its session, the
/// recogniser, the RMS voice-activity detector that decides when a turn has
/// ended, and the watchdogs that notice when a recognition task has quietly
/// died.
///
/// Capture and playback share one audio session and one engine; capture and
/// the engine's life live here (`VoiceAudioPipeline+Engine.swift` and
/// `+Audio.swift`), playback in `SpeechPlaybackSink`, and the synthesizer's
/// delegate on the controller (`VoiceConversationController+Speech.swift`).
///
/// What capture reads from the controller is the conversation state machine,
/// the partial transcript, and the published properties the chat view binds
/// to. Those reads go through `controller.`.
///
/// Holds its owner strongly and is built on demand by the controller — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
@MainActor
struct VoiceAudioPipeline {
    let controller: VoiceConversationController

}
