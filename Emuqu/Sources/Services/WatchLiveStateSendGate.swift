// The gate that lets one reply-carrying live-state send be out at a time.

import Foundation
import os
import WatchConnectivity

/// Lets one reply-carrying live-state send be out at a time. A Watch that
/// replies gives a success signal, so instead of counting timeouts the phone
/// holds later ticks until the reply or the error to the one in flight. Ticks
/// held this way still write the application context (`transportLiveStatePayload`).
struct WatchLiveStateSendGate: Sendable, Equatable {
    /// Process-wide, like `WatchConnectivityBridge.timeoutBreaker`: the
    /// transport runs on the bridge's `wcQueue` and the handlers on
    /// WatchConnectivity's own queue.
    static let inFlight = OSAllocatedUnfairLock(initialState: WatchLiveStateSendGate())

    private(set) var isSendInFlight = false

    mutating func admit(_ capability: WatchLiveStateCapability) -> LiveStateSendMode {
        guard capability == .repliesToLiveState else { return .withoutReply }
        guard !isSendInFlight else { return .heldForReply }
        isSendInFlight = true
        return .awaitingReply
    }

    /// The reply or the error to the send in flight arrived.
    mutating func settle() {
        isSendInFlight = false
    }
}
