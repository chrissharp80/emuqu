@testable import Emuqu
import Network
import StoreKit
import XCTest

/// When an AppTransaction lookup is tried again: only after an offline
/// answer, and only on a system event (the network path coming back, or the
/// scene becoming active), never on a timer.
@MainActor
final class AppTransactionRetryTests: XCTestCase {
    private final class FakeNetworkReturn: NetworkReturnEvents {
        private(set) var starts = 0
        private(set) var cancels = 0

        func start(onReturn: @escaping @Sendable () -> Void) { starts += 1 }
        func cancel() { cancels += 1 }
    }

    private final class ScriptedLookup {
        private var answers: [AppTransactionLookup]
        private(set) var calls = 0
        private(set) var verifiedCallbacks = 0

        init(_ answers: [AppTransactionLookup]) { self.answers = answers }

        func next() -> AppTransactionLookup {
            calls += 1
            return answers.isEmpty ? .otherError : answers.removeFirst()
        }

        func noteVerified() { verifiedCallbacks += 1 }
    }

    private func makeRetry(_ lookup: ScriptedLookup, network: FakeNetworkReturn) -> AppTransactionRetry {
        AppTransactionRetry(
            lookup: { lookup.next() },
            onVerified: { lookup.noteVerified() },
            networkReturn: network
        )
    }

    // MARK: - Network return trigger

    /// The monitor's first callback is the current path, not a change.
    func testTheFirstSatisfiedStatusDoesNotFire() {
        var trigger = NetworkReturnTrigger()
        XCTAssertFalse(trigger.noteStatus(.satisfied))
        XCTAssertFalse(trigger.noteStatus(.satisfied))
    }

    func testUnsatisfiedThenSatisfiedFiresOnce() {
        var trigger = NetworkReturnTrigger()
        XCTAssertFalse(trigger.noteStatus(.unsatisfied))
        XCTAssertTrue(trigger.noteStatus(.satisfied))
        XCTAssertFalse(trigger.noteStatus(.satisfied))
    }

    func testRequiresConnectionThenSatisfiedFires() {
        var trigger = NetworkReturnTrigger()
        XCTAssertFalse(trigger.noteStatus(.satisfied))
        XCTAssertFalse(trigger.noteStatus(.requiresConnection))
        XCTAssertTrue(trigger.noteStatus(.satisfied))
    }

    // MARK: - Retry coordinator

    /// An offline lookup waits for the network to return and then retries
    /// at once.
    func testAnOfflineLookupRetriesOnceWhenTheNetworkReturns() async {
        let lookup = ScriptedLookup([.offline, .verified])
        let network = FakeNetworkReturn()
        let retry = makeRetry(lookup, network: network)
        await retry.start()
        XCTAssertEqual(network.starts, 1)
        XCTAssertTrue(retry.isWaitingForNetwork)
        await retry.retryAfterNetworkReturn()
        XCTAssertEqual(lookup.calls, 2)
        XCTAssertEqual(lookup.verifiedCallbacks, 1)
        XCTAssertEqual(network.cancels, 1)
        XCTAssertFalse(retry.isWaitingForNetwork)
    }

    func testAnOfflineLookupRetriesOnTheNextSceneActivation() async {
        let lookup = ScriptedLookup([.offline, .verified])
        let network = FakeNetworkReturn()
        let retry = makeRetry(lookup, network: network)
        await retry.start()
        await retry.retryAfterSceneActive()
        await retry.retryAfterNetworkReturn()
        XCTAssertEqual(lookup.calls, 2)
        XCTAssertEqual(network.cancels, 1)
    }

    func testANonNetworkFailureIsNotRetried() async {
        let lookup = ScriptedLookup([.otherError])
        let network = FakeNetworkReturn()
        let retry = makeRetry(lookup, network: network)
        await retry.start()
        await retry.retryAfterSceneActive()
        await retry.retryAfterNetworkReturn()
        XCTAssertEqual(lookup.calls, 1)
        XCTAssertEqual(network.starts, 0)
    }

    func testAnUnverifiedAnswerIsNotRetried() async {
        let lookup = ScriptedLookup([.unverified])
        let network = FakeNetworkReturn()
        let retry = makeRetry(lookup, network: network)
        await retry.start()
        await retry.retryAfterSceneActive()
        XCTAssertEqual(lookup.calls, 1)
        XCTAssertEqual(lookup.verifiedCallbacks, 0)
    }

    // MARK: - Failure classification

    func testOnlyANetworkErrorCountsAsOffline() {
        let offline = StoreKitError.networkError(URLError(.notConnectedToInternet))
        XCTAssertEqual(AppTransactionLookup(failure: offline), .offline)
        XCTAssertEqual(AppTransactionLookup(failure: StoreKitError.systemError(URLError(.unknown))), .otherError)
        XCTAssertEqual(AppTransactionLookup(failure: URLError(.notConnectedToInternet)), .otherError)
    }
}
