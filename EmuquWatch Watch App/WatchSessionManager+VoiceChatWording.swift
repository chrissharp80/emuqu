// How the iPhone's voice-chat reply and state read on the Watch.

import Foundation

extension WatchSessionManager {
    /// The status line for a refused voice-chat request, worded like every
    /// other control refusal (`WatchMessageDecoding.controlReplyStatus`). Nil
    /// when the iPhone accepted it, or asked for its AI disclaimer, which has
    /// its own wording.
    nonisolated static func voiceChatRefusalStatus(_ reply: [String: Any]) -> String? {
        guard reply["ok"] as? Bool == false, reply["needsDisclaimer"] as? Bool != true else { return nil }
        return WatchMessageDecoding.controlReplyStatus(reply, sport: nil, successStatus: "")
    }

    /// The iPhone sends its voice-chat state as a fixed English token
    /// (`VoiceConversationController.State.watchLabel`); this is its word.
    /// Nil for "idle" or a token this build does not know, where each caller
    /// shows its own resting word ("Off" in a status line, "Talk to AI" on the
    /// button). The one table for both, so a new iOS state is added once.
    static func voiceChatStateWord(_ token: String) -> String? {
        switch token {
        case "starting": String(localized: "Connecting…")
        case "listening": String(localized: "Listening")
        case "thinking": String(localized: "Thinking…")
        case "speaking": String(localized: "Speaking")
        case "alert": String(localized: "Alert")
        default: nil
        }
    }
}
