import Foundation

/// The waits between reconnect attempts to a BLE sensor whose connect keeps
/// failing mid-workout. CoreBluetooth can answer a failing connect at once,
/// so a fixed short wait asked again every two seconds for the rest of the
/// workout; this doubles the wait up to a ceiling and starts over once the
/// sensor delivers again.
struct BLEReconnectBackoff: Equatable, Sendable {
    /// Seconds before each attempt; the last repeats. Two seconds is the
    /// first wait, as before; thirty keeps a sensor that comes back within a
    /// lap from waiting long.
    static let delays: [TimeInterval] = [2, 4, 8, 16, 30]

    private(set) var failures = 0

    /// The wait before the next attempt, counting this failure.
    mutating func nextDelay() -> TimeInterval {
        defer { failures += 1 }
        return Self.delays[min(failures, Self.delays.count - 1)]
    }

    /// The sensor delivered, or the link was let go: the next failure waits
    /// the shortest time again.
    mutating func reset() {
        failures = 0
    }
}
