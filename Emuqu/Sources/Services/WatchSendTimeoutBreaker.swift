// The live-state transport's send-timeout circuit breaker.

import Foundation
import os
import WatchConnectivity

/// The send-timeout circuit breaker's state (`WatchConnectivityBridge`'s
/// live-state transport). `timeouts` counts send timeouts since reachability
/// last came back. The breaker opens when the count reaches `threshold` and
/// stays open for `cooldown`; after that sends are tried again, and with the
/// count still at the threshold, the next timeout opens it again at once.
/// `sendMessage` without a reply handler reports failures only, so a cooldown,
/// not a successful send, is what closes it short of reachability returning.
struct WatchSendTimeoutBreaker: Sendable, Equatable {
    static let threshold = 3
    static let cooldown: TimeInterval = 30

    private(set) var timeouts = 0
    private(set) var openedAt: Date?

    func isOpen(at now: Date) -> Bool {
        guard timeouts >= Self.threshold, let openedAt else { return false }
        return now.timeIntervalSince(openedAt) < Self.cooldown
    }

    mutating func noteTimeout(at now: Date) {
        timeouts += 1
        if timeouts >= Self.threshold, !isOpen(at: now) { openedAt = now }
    }
}
