@testable import Emuqu
import XCTest

/// Trail search takes one fix through `LocationFinder`: denied access points
/// the user at Settings, a lookup that ends without a fix offers "Try
/// again", and a lookup the sheet cancelled shows nothing.
final class TrailSearchLocationFailureTests: XCTestCase {
    func testDeniedAccessPointsAtSettings() {
        XCTAssertEqual(TrailSearchLocationFailure.of(LocationFinder.LookupError.permissionDenied), .denied)
    }

    func testALookupWithoutAFixOffersTryAgain() {
        XCTAssertEqual(TrailSearchLocationFailure.of(LocationFinder.LookupError.timeout), .gaveUp)
        XCTAssertEqual(TrailSearchLocationFailure.of(LocationFinder.LookupError.noFix), .gaveUp)
        XCTAssertEqual(TrailSearchLocationFailure.of(LocationFinder.LookupError.locationServicesDisabled), .gaveUp)
    }

    func testACancelledLookupShowsNothing() {
        XCTAssertEqual(TrailSearchLocationFailure.of(CancellationError()), .cancelled)
    }
}
