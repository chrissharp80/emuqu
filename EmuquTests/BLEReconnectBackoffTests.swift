@testable import Emuqu
import XCTest

/// A BLE sensor whose connect keeps failing mid-workout is asked for again
/// after waits that double up to a ceiling, not every two seconds for the
/// rest of the workout; a sensor that delivers again starts the waits over.
final class BLEReconnectBackoffTests: XCTestCase {
    func testWaitsDoubleUpToTheCeilingThenRepeatIt() {
        var backoff = BLEReconnectBackoff()
        let waits = (0 ..< 7).map { _ in backoff.nextDelay() }
        XCTAssertEqual(waits, [2, 4, 8, 16, 30, 30, 30])
    }

    func testResetStartsTheWaitsOver() {
        var backoff = BLEReconnectBackoff()
        _ = backoff.nextDelay()
        _ = backoff.nextDelay()
        backoff.reset()
        XCTAssertEqual(backoff.failures, 0)
        XCTAssertEqual(backoff.nextDelay(), 2)
    }
}
