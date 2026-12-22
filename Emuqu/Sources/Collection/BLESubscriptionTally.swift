// The measurement subscriptions a BLE sensor link is waiting on.

@preconcurrency import CoreBluetooth
import Foundation

/// The measurement subscriptions a BLE sensor link is waiting on, from
/// service discovery to the notification-state answer for each
/// characteristic. A link counts as connected only once a subscription is
/// confirmed; when every awaited step has failed and none is confirmed, the
/// link can deliver nothing and is ended rather than left looking connected.
struct BLESubscriptionTally {
    /// Characteristics whose notifications the sensor confirmed.
    private(set) var confirmed: Set<CBUUID> = []
    private var awaited = 0

    /// A fresh link: nothing confirmed, nothing awaited.
    mutating func reset() {
        confirmed = []
        awaited = 0
    }

    /// Discovery found `steps` services, each now looked into.
    mutating func expect(_ steps: Int) {
        awaited = steps
    }

    /// One awaited step finished and opened `next` further ones (a service's
    /// characteristics found, each now subscribing; zero when it failed).
    /// True when nothing is awaited and nothing is confirmed.
    mutating func settle(opening next: Int = 0) -> Bool {
        awaited = max(0, awaited - 1) + next
        return awaited == 0 && confirmed.isEmpty
    }

    /// The sensor confirmed notifications on `characteristic`.
    mutating func confirm(_ characteristic: CBUUID) {
        confirmed.insert(characteristic)
        awaited = max(0, awaited - 1)
    }
}
