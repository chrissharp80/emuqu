@testable import Emuqu
import XCTest

/// The paired foot pods and ergs are one stored list each. A list that does
/// not decode must not read as "no sensors": the next pairing would save a
/// one-sensor list over it and every other paired sensor would be gone.
@MainActor
final class KnownSensorListTests: XCTestCase {
    private let footPodKey = "fitness.footpod.knownDevices"
    private let ergKey = "fitness.concept2.knownDevices"

    /// An empty defaults suite of its own per test.
    private func freshDefaults(_ name: String = #function) -> UserDefaults {
        let suite = "KnownSensorListTests.\(name)"
        let made = UserDefaults(suiteName: suite) ?? .standard
        made.removePersistentDomain(forName: suite)
        return made
    }

    func testAFootPodListStoredWithoutThePowerFlagLoads() {
        let defaults = freshDefaults()
        defaults.set(Data(#"[{"id":"X","name":"Pod"}]"#.utf8), forKey: footPodKey)
        let pod = FootPodManager(defaults: defaults)
        XCTAssertEqual(pod.knownDevices.map(\.id), ["X"])
        XCTAssertEqual(pod.knownDevices.first?.supportsPower, false)
    }

    func testAnUnreadableFootPodListIsKeptAside() {
        let defaults = freshDefaults()
        let garbage = Data("not a list".utf8)
        defaults.set(garbage, forKey: footPodKey)
        let pod = FootPodManager(defaults: defaults)
        XCTAssertTrue(pod.knownDevices.isEmpty)
        XCTAssertEqual(defaults.data(forKey: footPodKey + ".unreadable"), garbage)
    }

    func testAnUnreadableErgListIsKeptAside() {
        let defaults = freshDefaults()
        let garbage = Data("not a list".utf8)
        defaults.set(garbage, forKey: ergKey)
        let erg = Concept2Manager(defaults: defaults)
        XCTAssertTrue(erg.knownDevices.isEmpty)
        XCTAssertEqual(defaults.data(forKey: ergKey + ".unreadable"), garbage)
    }

    func testAReadableListLeavesNothingAside() {
        let defaults = freshDefaults()
        defaults.set(Data(#"[{"id":"E","name":"PM5"}]"#.utf8), forKey: ergKey)
        let erg = Concept2Manager(defaults: defaults)
        XCTAssertEqual(erg.knownDevices.map(\.id), ["E"])
        XCTAssertNil(defaults.data(forKey: ergKey + ".unreadable"))
    }
}
