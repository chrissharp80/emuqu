// How one live tick goes out to the Watch over sendMessage.

import Foundation
import os
import WatchConnectivity

/// How one live tick goes out over `sendMessage`.
enum LiveStateSendMode: Equatable {
    /// No reply handler; failures alone come back (`WatchSendTimeoutBreaker`).
    case withoutReply
    /// With a reply handler; exactly one of reply or error runs (WCSession.h).
    case awaitingReply
    /// A reply-carrying send is still out; this tick goes by context only.
    case heldForReply
}
