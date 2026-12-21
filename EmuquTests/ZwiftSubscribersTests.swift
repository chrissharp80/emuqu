@preconcurrency import CoreBluetooth
@testable import Emuqu
import XCTest

/// Zwift subscribes to heart rate and power from one central. It is one
/// subscriber, and it stays one until it has left both characteristics:
/// unpairing power alone must not drop the heart rate subscriber.
final class ZwiftSubscribersTests: XCTestCase {
    private let zwift = UUID()
    private let other = UUID()
    private let heartRate = ZwiftPeripheralBroadcaster.heartRateMeasurementChar_UUID
    private let power = ZwiftPeripheralBroadcaster.cyclingPowerMeasurementChar_UUID

    func testOneCentralOnBothCharacteristicsCountsOnce() {
        var subscribers = ZwiftSubscribers()
        subscribers.add(zwift, heartRate)
        subscribers.add(zwift, power)
        XCTAssertEqual(subscribers.count, 1)
    }

    func testLeavingOneCharacteristicKeepsTheSubscriber() {
        var subscribers = ZwiftSubscribers()
        subscribers.add(zwift, heartRate)
        subscribers.add(zwift, power)
        subscribers.remove(zwift, power)
        XCTAssertEqual(subscribers.count, 1)
        subscribers.remove(zwift, heartRate)
        XCTAssertEqual(subscribers.count, 0)
    }

    func testTwoCentralsCountTwiceAndRemoveAllClearsThem() {
        var subscribers = ZwiftSubscribers()
        subscribers.add(zwift, heartRate)
        subscribers.add(other, power)
        XCTAssertEqual(subscribers.count, 2)
        subscribers.removeAll()
        XCTAssertEqual(subscribers.count, 0)
    }

    func testRemovingAnUnknownCentralChangesNothing() {
        var subscribers = ZwiftSubscribers()
        subscribers.add(zwift, heartRate)
        subscribers.remove(other, heartRate)
        XCTAssertEqual(subscribers.count, 1)
    }
}
