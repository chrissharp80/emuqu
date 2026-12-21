@testable import Emuqu
import XCTest

/// The registry the launch alert and launch auto-recovery share
/// (`InterruptedWorkoutAutoRecovery`, SessionRecoveryCoordinator+InterruptedRecording.swift).
/// A waiter is resumed by the recovery's `end`, by its limit, or at once by
/// its own cancellation, and cancelling a waiter never releases the
/// recovery it waited on.
final class InterruptedWorkoutAutoRecoveryTests: XCTestCase {
    /// A cancelled wait returns at once, well inside an hour's limit, and
    /// auto-recovery keeps its registration.
    func testACancelledWaitReturnsAtOnceAndLeavesTheRecoveryRegistered() async {
        let id = UUID()
        InterruptedWorkoutAutoRecovery.begin(id)
        defer { InterruptedWorkoutAutoRecovery.end(id) }
        let returned = expectation(description: "the wait returned")
        let waiting = Task {
            await InterruptedWorkoutAutoRecovery.waitUntilDone(id, limit: 3600)
            returned.fulfill()
        }
        waiting.cancel()
        await fulfillment(of: [returned], timeout: 5)
        XCTAssertTrue(InterruptedWorkoutAutoRecovery.isRunning(id), "the cancelled waiter released the recovery")
    }

    /// `end` resumes every waiter on that recovery. A waiter that had not
    /// parked yet when `end` ran sees no recovery and returns at once.
    func testEndResumesEveryWaiter() async {
        let id = UUID()
        InterruptedWorkoutAutoRecovery.begin(id)
        let first = expectation(description: "first waiter resumed")
        let second = expectation(description: "second waiter resumed")
        Task {
            await InterruptedWorkoutAutoRecovery.waitUntilDone(id, limit: 3600)
            first.fulfill()
        }
        Task {
            await InterruptedWorkoutAutoRecovery.waitUntilDone(id, limit: 3600)
            second.fulfill()
        }
        InterruptedWorkoutAutoRecovery.end(id)
        await fulfillment(of: [first, second], timeout: 5)
    }

    /// A wait on a session no recovery holds returns at once.
    func testWaitingOnASessionNoRecoveryHoldsReturnsAtOnce() async {
        let returned = expectation(description: "the wait returned")
        Task {
            await InterruptedWorkoutAutoRecovery.waitUntilDone(UUID(), limit: 3600)
            returned.fulfill()
        }
        await fulfillment(of: [returned], timeout: 5)
    }

    /// The limit resumes a waiter whose recovery has not ended.
    func testTheLimitResumesAWaiterWhoseRecoveryHasNotEnded() async {
        let id = UUID()
        InterruptedWorkoutAutoRecovery.begin(id)
        defer { InterruptedWorkoutAutoRecovery.end(id) }
        let returned = expectation(description: "the wait returned")
        Task {
            await InterruptedWorkoutAutoRecovery.waitUntilDone(id, limit: 0.1)
            returned.fulfill()
        }
        await fulfillment(of: [returned], timeout: 5)
        XCTAssertTrue(InterruptedWorkoutAutoRecovery.isRunning(id))
    }
}
