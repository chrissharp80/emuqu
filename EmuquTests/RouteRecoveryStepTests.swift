@testable import Emuqu
import XCTest

/// Recovering a crash-shortened workout from Apple Health changes the archive
/// only on an answer: a passive-distance read that failed or timed out is not
/// "no extra distance", and the user is told Health could not be read.
@MainActor
final class RouteRecoveryStepTests: XCTestCase {
    func testAPassiveDistanceStepWithNoAnswerChangesNothing() {
        XCTAssertEqual(SessionRecoveryCoordinator.passiveDistanceStep(nil, recorded: 1000), .unanswered)
    }

    func testAPassiveDistanceWithinTheMarginIsNotBetter() {
        XCTAssertEqual(SessionRecoveryCoordinator.passiveDistanceStep(1040, recorded: 1000), .notBetter)
    }

    func testAPassiveDistanceBeyondTheMarginRewritesTheWorkout() {
        XCTAssertEqual(SessionRecoveryCoordinator.passiveDistanceStep(1200, recorded: 1000), .rewrite(meters: 1200))
        XCTAssertEqual(SessionRecoveryCoordinator.passiveDistanceStep(60, recorded: nil), .rewrite(meters: 60))
    }

    func testTheUnansweredRouteMessageSaysHealthCouldNotBeRead() {
        let unanswered = RecoveredRouteFromWatchButton.routeRecoveryMessage(.healthUnanswered)
        XCTAssertNotEqual(unanswered, RecoveredRouteFromWatchButton.routeRecoveryMessage(.noRoute))
        XCTAssertNotEqual(unanswered, RecoveredRouteFromWatchButton.routeRecoveryMessage(.failed))
    }
}
