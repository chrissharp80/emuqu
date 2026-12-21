@testable import Emuqu
import XCTest

/// The strap screens forget a strap through one intent. Forgetting the strap
/// connected now drops its link first, forgetting one being connected
/// cancels that connect first, and any other strap is only removed from the
/// list: removed alone, a live link would stay up to a strap the app no
/// longer lists (the connection panel's Remove did that).
@MainActor
final class StrapSensorActionsTests: XCTestCase {
    /// The pairings these tests write, put back afterwards.
    private func keepingPairings(_ body: @MainActor () -> Void) {
        let defaults = SharedUserDefaults.appGroup
        let devices = defaults.object(forKey: UserDefaultsKeys.knownDevices)
        body()
        defaults.set(devices, forKey: UserDefaultsKeys.knownDevices)
    }

    private func manager(pairing ids: [String]) -> PolarManager {
        let manager = PolarManager()
        manager.pairings.knownDevices = []
        for id in ids { manager.pairings.addKnownDevice(id: id, name: "Polar H10 \(id)", deviceType: .h10) }
        return manager
    }

    func testForgettingTheConnectedStrapDropsItsLinkThenRemovesIt() {
        keepingPairings {
            let manager = manager(pairing: ["A"])
            manager.linkState.connectionState = .connected
            manager.linkState.connectedDeviceId = "A"
            manager.sensorActions.forget(deviceId: "A")
            XCTAssertEqual(manager.connectionState, .disconnected)
            XCTAssertNil(manager.connectedDeviceId)
            XCTAssertFalse(manager.pairings.knownDevices.contains { $0.id == "A" })
        }
    }

    func testForgettingTheStrapBeingConnectedCancelsTheConnect() {
        keepingPairings {
            let manager = manager(pairing: ["A"])
            manager.linkState.connectionState = .connecting
            manager.linkState.pendingDeviceId = "A"
            manager.sensorActions.forget(deviceId: "A")
            XCTAssertEqual(manager.connectionState, .disconnected)
            XCTAssertNil(manager.linkState.pendingDeviceId)
            XCTAssertFalse(manager.pairings.knownDevices.contains { $0.id == "A" })
        }
    }

    func testForgettingAnotherStrapLeavesTheLinkUp() {
        keepingPairings {
            let manager = manager(pairing: ["A", "B"])
            manager.linkState.connectionState = .connected
            manager.linkState.connectedDeviceId = "B"
            manager.sensorActions.forget(deviceId: "A")
            XCTAssertEqual(manager.connectionState, .connected)
            XCTAssertEqual(manager.connectedDeviceId, "B")
            XCTAssertEqual(manager.pairings.knownDevices.map(\.id), ["B"])
        }
    }

    func testTheStrapFeedsARecordingWhileStreamingOrRecordingOnTheStrap() {
        let manager = PolarManager()
        XCTAssertFalse(manager.sensorActions.feedsRecording)
        manager.stream.isStreaming = true
        XCTAssertTrue(manager.sensorActions.feedsRecording)
        manager.stream.isStreaming = false
        manager.deviceRecording.recordingState = .recording
        XCTAssertTrue(manager.sensorActions.feedsRecording)
    }
}
