@testable import Emuqu
import XCTest

/// The one start-latency number: Start tap → recording screen on screen,
/// measured once per tap.
@MainActor
final class WorkoutStartLatencyTrackerTests: XCTestCase {
    private let tap = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheGapFromTapToScreenIsMeasuredOnce() {
        let tracker = WorkoutStartLatencyTracker()
        tracker.recordTap(at: tap)
        XCTAssertEqual(tracker.recordRecordingScreenShown(at: tap.addingTimeInterval(0.072)), 72)
        XCTAssertNil(tracker.recordRecordingScreenShown(at: tap.addingTimeInterval(1)), "one measurement per tap")
    }

    /// A Watch start records no tap; a start that threw leaves none behind.
    func testAnAbandonedStartLeavesNoTapToMeasure() {
        let tracker = WorkoutStartLatencyTracker()
        tracker.recordTap(at: tap)
        tracker.recordStartAbandoned()
        XCTAssertNil(tracker.recordRecordingScreenShown(at: tap.addingTimeInterval(0.1)))
    }

    func testATapOlderThanAMinuteIsNotThisStarts() {
        let tracker = WorkoutStartLatencyTracker()
        tracker.recordTap(at: tap)
        XCTAssertNil(tracker.recordRecordingScreenShown(at: tap.addingTimeInterval(61)))
    }
}
