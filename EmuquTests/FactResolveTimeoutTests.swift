@testable import Emuqu
import os
import XCTest

/// A bounded wait ends at the first of the operation, the deadline and the
/// caller's cancellation, and cancels what lost unless the caller keeps the
/// operation running to warm a cache.
final class FactResolveTimeoutTests: XCTestCase {
    private let short = AssistantTimeout(seconds: 0.05)
    /// The most a test waits for a racer to notice it was cancelled.
    private let settle = Duration.seconds(1)

    /// Polls `condition` until it holds or `settle` passes.
    private func eventually(_ condition: @Sendable () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + settle
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func testAnOperationThatFinishesFirstWins() async {
        let value: Int? = await FactResolveTimeout.withTimeout(AssistantTimeout(seconds: 5)) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testTheDeadlineCancelsTheOperation() async throws {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let value: Int? = await FactResolveTimeout.withTimeout(short) {
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                cancelled.withLock { $0 = true }
            }
            return 1
        }
        XCTAssertNil(value)
        let sawCancel = try await eventually { cancelled.withLock { $0 } }
        XCTAssertTrue(sawCancel, "the operation the deadline beat kept running")
    }

    func testKeepRunningLetsAnOperationThatWarmsACacheFinish() async throws {
        let finished = OSAllocatedUnfairLock(initialState: false)
        let value: Int? = await FactResolveTimeout.withTimeout(short, onDeadline: .keepRunning) {
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return nil
            }
            finished.withLock { $0 = true }
            return 1
        }
        XCTAssertNil(value)
        let didFinish = try await eventually { finished.withLock { $0 } }
        XCTAssertTrue(didFinish, "a cache-warming operation was cancelled at the deadline")
    }

    /// The user's Stop cancels the turn's task; the wait inside it ends at
    /// once instead of at its deadline.
    func testTheCallersCancellationEndsTheWait() async throws {
        let waiting = Task {
            await FactResolveTimeout.withTimeout(AssistantTimeout(seconds: 10)) { () -> Int? in
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return nil
                }
                return 1
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        let cancelledAt = ContinuousClock.now
        waiting.cancel()
        let value = await waiting.value
        XCTAssertNil(value)
        XCTAssertLessThan(ContinuousClock.now - cancelledAt, settle, "the wait outlived the caller's cancellation")
    }
}
