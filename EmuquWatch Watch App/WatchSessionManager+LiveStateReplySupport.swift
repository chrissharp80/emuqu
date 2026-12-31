// The application-context key that tells the iPhone this build answers
// live-state messages.

import Foundation

extension WatchSessionManager {
    /// The application-context key that tells the iPhone this build answers
    /// live-state messages (`session(_:didReceiveMessage:replyHandler:)`), so
    /// the iPhone can send them with a reply handler. The iPhone spells the
    /// same string (`WatchLiveStateCapability.replySupportKey`).
    nonisolated static let liveStateReplyKey = "supportsLiveStateReply"

    /// `context` with the reply-support key set. Every context this app writes
    /// carries it, because each write replaces the whole context the iPhone
    /// reads.
    nonisolated static func withLiveStateReplySupport(_ context: [String: Any]) -> [String: Any] {
        var marked = context
        marked[liveStateReplyKey] = true
        return marked
    }
}
