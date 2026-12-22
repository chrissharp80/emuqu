// What the Watch app says about its live-state channel.

import Foundation
import os
import WatchConnectivity

/// What the Watch app says about its live-state channel, read from the
/// application context it sends (`WCSession.receivedApplicationContext`).
/// A Watch build that answers live-state messages puts
/// `replySupportKey: true` there (`WatchSessionManager.advertiseLiveStateReply`);
/// an older build leaves it out, and its sends keep the timeout breaker.
enum WatchLiveStateCapability: Equatable {
    case sendWithoutReply
    case repliesToLiveState

    /// The context key; the Watch app spells the same string.
    static let replySupportKey = "supportsLiveStateReply"

    static func from(watchContext: [String: Any]) -> WatchLiveStateCapability {
        watchContext[replySupportKey] as? Bool == true ? .repliesToLiveState : .sendWithoutReply
    }
}
