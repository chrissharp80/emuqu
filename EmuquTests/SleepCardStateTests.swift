@testable import Emuqu
import XCTest

/// The morning sleep card says what the live read found at once: no sleep
/// yet and nothing to estimate from waits for Apple Health's sleep, a read
/// Apple Health did not answer is never shown as a night with no sleep, and
/// sleep found (including after a `sleepDataVersion` refetch) is loaded.
final class SleepCardStateTests: XCTestCase {
    func testNoSleepAndNoFallbackWaitsForHealthSleep() {
        XCTAssertEqual(SleepCardState.after(.success(nil)), .waitingForHealthSleep)
    }

    func testAnUnansweredReadIsUnanswered() {
        XCTAssertEqual(SleepCardState.after(.failure(CocoaError(.fileReadNoPermission))), .unanswered)
    }

    func testSleepFoundOnARefetchIsLoaded() {
        XCTAssertEqual(SleepCardState.after(.success(SnapshotFixtures.sleepData())), .loaded)
    }
}
