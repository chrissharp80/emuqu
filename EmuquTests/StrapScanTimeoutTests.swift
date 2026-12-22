@testable import Emuqu
import XCTest

/// A strap scan the user started and never stopped (the sheet closed, the
/// user walked away) ends on its own, so it does not keep the radio busy.
@MainActor
final class StrapScanTimeoutTests: XCTestCase {
    private func scanning(timeout: TimeInterval) -> (PolarManager, StrapDiscoveryCoordinator) {
        let radio = FakeStrapRadio()
        radio.keepSearchOpen()
        let manager = PolarManager(radio: radio)
        manager.discoveryResults.scanTimeoutSec = timeout
        let discovery = StrapDiscoveryCoordinator(
            link: manager.link, found: manager.discoveryResults, pairings: manager.pairings,
            stream: manager.stream, prepareRadio: {}
        )
        return (manager, discovery)
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(TestTiming.s(timeout))
        while !condition() {
            guard Date() < deadline else { return false }
            await sleepQuietly(20_000_000, context: "test wait")
        }
        return true
    }

    func testAScanLeftRunningStopsOnItsOwn() async {
        let (manager, discovery) = scanning(timeout: 0.05)
        discovery.startScanning()
        XCTAssertEqual(manager.connectionState, .scanning)
        let stopped = await waitUntil { manager.connectionState == .disconnected }
        XCTAssertTrue(stopped, "the scan is still running past its timeout")
        XCTAssertNil(manager.discoveryResults.searchTask)
    }

    func testStoppingTheScanCancelsItsTimeout() {
        let (manager, discovery) = scanning(timeout: 60)
        discovery.startScanning()
        XCTAssertNotNil(manager.discoveryResults.scanTimeoutTask)
        discovery.stopScanning()
        XCTAssertNil(manager.discoveryResults.scanTimeoutTask)
        XCTAssertEqual(manager.connectionState, .disconnected)
    }
}
