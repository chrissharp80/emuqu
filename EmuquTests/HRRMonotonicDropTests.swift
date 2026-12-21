@testable import Emuqu
import XCTest

/// The 1- and 2-minute recovery the workout summary shows is read from every
/// reading the capture took (`HRRCaptureService.inOffsetOrder`), none left
/// out for how it compares with the others or with the rate at Stop. Cole
/// 1999 defines recovery as the fall from the rate at Stop; a filter on how a
/// reading looks would hide only the poor recoveries.
final class HRRMonotonicDropTests: XCTestCase {
    private func sample(offsetSec: Int, drop: Int, peakHR: Int = 170) -> HRRSample {
        HRRSample(
            offsetSec: offsetSec,
            hr: peakHR - drop,
            drop: drop,
            peakHR: peakHR,
            provenance: .strap
        )
    }

    func testImprovingRecoveryIsShownWhole() {
        let kept = HRRCaptureService.inOffsetOrder([sample(offsetSec: 60, drop: 30), sample(offsetSec: 120, drop: 45)])
        XCTAssertEqual(kept.bestAtOneMinute?.drop, 30)
        XCTAssertEqual(kept.bestAtTwoMinutes?.drop, 45)
    }

    /// 45 bpm at one minute, then 24 at two: both are shown as measured.
    func testATwoMinuteReadingUnderTheOneMinuteReadingIsShown() {
        let kept = HRRCaptureService.inOffsetOrder([sample(offsetSec: 60, drop: 45), sample(offsetSec: 120, drop: 24)])
        XCTAssertEqual(kept.bestAtOneMinute?.drop, 45)
        XCTAssertEqual(kept.bestAtTwoMinutes?.drop, 24)
    }

    /// A rate above the one at Stop is a one-minute recovery below zero, and
    /// it is the reading graded against the 12 bpm convention.
    func testARiseAfterStopIsTheGradedOneMinuteReading() {
        let kept = HRRCaptureService.inOffsetOrder([sample(offsetSec: 120, drop: 20), sample(offsetSec: 60, drop: -4)])
        XCTAssertEqual(kept.gradedAtOneMinute?.drop, -4)
    }
}
