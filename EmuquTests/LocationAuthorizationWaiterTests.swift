import CoreLocation
@testable import Emuqu
import XCTest

/// The location permission wait is driven by the delegate callback, not a
/// timer: one answer resumes every waiter, and an unanswered prompt past the
/// assistant's ceiling is reported as pending rather than as a failed fix.
@MainActor
final class LocationAuthorizationWaiterTests: XCTestCase {
    func testAnswerAlreadyKnownReturnsWithoutRequesting() async {
        let waiter = LocationAuthorizationWaiter()
        var requests = 0
        let status = await waiter.awaitAnswer(currentStatus: .denied) { requests += 1 }
        XCTAssertEqual(status, .denied)
        XCTAssertEqual(requests, 0)
    }

    func testOneCallbackResumesTwoConcurrentRequests() async {
        let waiter = LocationAuthorizationWaiter()
        let first = Task { await waiter.awaitAnswer(currentStatus: .notDetermined) {} }
        let second = Task { await waiter.awaitAnswer(currentStatus: .notDetermined) {} }
        await waitUntil { waiter.pendingCount == 2 }
        waiter.receive(.authorizedWhenInUse)
        let answers = await [first.value, second.value]
        XCTAssertEqual(answers, [.authorizedWhenInUse, .authorizedWhenInUse])
        XCTAssertEqual(waiter.pendingCount, 0)
    }

    func testUndeterminedCallbackKeepsWaiting() async {
        let waiter = LocationAuthorizationWaiter()
        let pending = Task { await waiter.awaitAnswer(currentStatus: .notDetermined) {} }
        await waitUntil { waiter.pendingCount == 1 }
        waiter.receive(.notDetermined)
        XCTAssertEqual(waiter.pendingCount, 1)
        waiter.receive(.denied)
        let answer = await pending.value
        XCTAssertEqual(answer, .denied)
    }

    func testUnansweredPromptGivesPendingWording() {
        let value = WorkoutLiveCoachingNamespace.noRoutingFixValue(status: .notDetermined)
        guard case let .missing(_, detail) = value else { return XCTFail("expected missing, got \(value)") }
        XCTAssertTrue(detail?.contains("waiting for your location permission answer") == true, detail ?? "nil")
    }

    func testAnsweredPromptKeepsNoFixWording() {
        let value = WorkoutLiveCoachingNamespace.noRoutingFixValue(status: .authorizedWhenInUse)
        guard case let .missing(_, detail) = value else { return XCTFail("expected missing, got \(value)") }
        XCTAssertTrue(detail?.contains("couldn't find the user's location") == true, detail ?? "nil")
        XCTAssertFalse(detail?.contains("pipeline") == true, "the model repeats this text to the user")
    }

    /// Yields the main actor until the waiters have registered. Each yield
    /// lets the pending tasks run; no clock is involved.
    private func waitUntil(_ condition: () -> Bool) async {
        while !condition() { await Task.yield() }
    }
}
