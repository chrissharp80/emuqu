import CoreLocation
@testable import Emuqu
import XCTest

/// Trail search waits for its first fix through continuous updates: "no fix
/// yet" keeps waiting, denied access ends the wait, and any other failure
/// gives up so the sheet offers "Try again".
final class SearchLocationProbeOutcomeTests: XCTestCase {
    func testNoFixYetKeepsWaiting() {
        XCTAssertEqual(SearchLocationProbe.outcome(for: .locationUnknown), .keepWaiting)
    }

    func testDeniedAccessEndsTheWait() {
        XCTAssertEqual(SearchLocationProbe.outcome(for: .denied), .denied)
    }

    func testNetworkFailureGivesUp() {
        XCTAssertEqual(SearchLocationProbe.outcome(for: .network), .gaveUp)
    }

    func testFailureThatIsNoLocationErrorGivesUp() {
        XCTAssertEqual(SearchLocationProbe.outcome(for: nil), .gaveUp)
    }
}
