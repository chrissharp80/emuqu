import CoreLocation
@testable import Emuqu
import XCTest

/// The geocoder backoff counts real failures and deliberate no-result
/// answers, never the app's own cancellation of a request it gave up on.
@MainActor
final class GeocodeBackoffCountingTests: XCTestCase {
    private func makeService() -> RoadGeocodingService {
        let location = AppDependencies.current.location
        return RoadGeocodingService(ambientLocationService: location.ambientLocationService, roadGraph: location.roadGraphService)
    }

    func testTheAppsOwnCancellationDoesNotArmTheBackoff() async {
        let service = makeService()
        for _ in 0 ..< 3 {
            let outcome = await service.geocoderRequest { throw CLError(.geocodeCanceled) }
            service.noteFailure(outcome, context: "test")
        }
        XCTAssertEqual(service.consecutiveFailures, 0)
    }

    func testNetworkFailuresStillCount() async {
        let service = makeService()
        for _ in 0 ..< 3 {
            let outcome = await service.geocoderRequest { throw CLError(.network) }
            service.noteFailure(outcome, context: "test")
        }
        XCTAssertEqual(service.consecutiveFailures, 3)
    }

    func testOutcomesAreClassifiedByErrorCode() {
        XCTAssertTrue(GeocodeOutcome(error: CLError(.geocodeFoundNoResult)).countsTowardBackoff)
        XCTAssertTrue(GeocodeOutcome(error: DeadlineExpired(seconds: 5)).countsTowardBackoff)
        XCTAssertTrue(GeocodeOutcome(error: CLError(.locationUnknown)).countsTowardBackoff)
        XCTAssertFalse(GeocodeOutcome(error: CancellationError()).countsTowardBackoff)
        XCTAssertTrue(GeocodeOutcome(placemarks: []).countsTowardBackoff, "an empty answer backs off on purpose")
    }
}
