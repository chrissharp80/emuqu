@testable import Emuqu
import XCTest

/// The order a Watch start is refused in, decided before the recorder is
/// bound: an unknown sport, a user the paywall stops, a phone whose
/// collector is not built yet, then a strap recording on its own.
final class WatchWorkoutControlTests: XCTestCase {
    private let ready = WatchWorkoutControl.StartFacts(
        sport: .run, needsUnlock: false, phoneReady: true, strapRecordsOnItsOwn: false
    )

    func testAStartThePhoneCanTakeIsNotRefused() {
        XCTAssertNil(WatchWorkoutControl.refusal(before: ready))
    }

    func testAnUnknownSportIsRefusedFirst() {
        var facts = ready
        facts.sport = nil
        facts.needsUnlock = true
        facts.phoneReady = false
        XCTAssertEqual(WatchWorkoutControl.refusal(before: facts), .unknownSport)
    }

    func testAUserThePaywallStopsIsToldToUnlock() {
        var facts = ready
        facts.needsUnlock = true
        facts.strapRecordsOnItsOwn = true
        XCTAssertEqual(WatchWorkoutControl.refusal(before: facts), .needsUnlock)
    }

    /// A request that wakes the app before the collector exists is answered,
    /// not dropped.
    func testAStartBeforeTheCollectorExistsSaysThePhoneIsNotReady() {
        var facts = ready
        facts.phoneReady = false
        XCTAssertEqual(WatchWorkoutControl.refusal(before: facts), .phoneNotReady)
    }

    func testAStrapRecordingOnItsOwnRefusesTheStart() {
        var facts = ready
        facts.strapRecordsOnItsOwn = true
        XCTAssertEqual(WatchWorkoutControl.refusal(before: facts), .strapBusy)
    }
}
