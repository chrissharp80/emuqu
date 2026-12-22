@testable import Emuqu
import XCTest

/// A heart rate that rose again between the 1- and 2-minute readings means
/// the user was moving again after Stop: the 2-minute figure is shown as a
/// rate, not graded or averaged as a recovery drop. The reported walk: peak
/// 157, about 140 at Stop, 122 at +60 s and 130 at +120 s.
@MainActor
final class HRRRoseAgainTests: XCTestCase {
    private let walk = [
        HRRSample(offsetSec: 60, hr: 122, drop: 18, peakHR: 140, provenance: .strap, sessionPeakHR: 157),
        HRRSample(offsetSec: 120, hr: 130, drop: 10, peakHR: 140, provenance: .strap, sessionPeakHR: 157)
    ]

    private let steady = [
        HRRSample(offsetSec: 60, hr: 128, drop: 22, peakHR: 150, provenance: .strap),
        HRRSample(offsetSec: 120, hr: 112, drop: 38, peakHR: 150, provenance: .strap)
    ]

    func testARiseAfterTheFirstMinuteIsNoRecoveryReading() {
        XCTAssertTrue(walk.roseAfterFirstMinute)
        XCTAssertNil(walk.recoveryAtTwoMinutes)
        XCTAssertEqual(walk.bestAtTwoMinutes?.hr, 130, "the reading itself is kept")
    }

    func testAFallingHeartRateKeepsItsTwoMinuteRecovery() {
        XCTAssertFalse(steady.roseAfterFirstMinute)
        XCTAssertEqual(steady.recoveryAtTwoMinutes?.drop, 38)
    }

    func testApplesOneMinuteValueIsNotComparedWithTheTwoMinuteRate() {
        let apple = [
            HRRSample(offsetSec: 60, hr: 100, drop: 30, peakHR: 130, provenance: .healthKitComputed),
            HRRSample(offsetSec: 120, hr: 110, drop: 20, peakHR: 130, provenance: .watchSamples)
        ]
        XCTAssertFalse(apple.roseAfterFirstMinute)
    }

    func testBothReportBlocksSayTheHeartRateRoseAgain() throws {
        let note = try XCTUnwrap(hrrRoseAgainNote(walk.shown(from: .peak), bundle: LanguageManager.appBundle))
        XCTAssertTrue(note.contains("122 → 130"), note)
        XCTAssertNil(hrrRoseAgainNote(steady, bundle: LanguageManager.appBundle))
    }

    /// The key-figures tile names vagal reactivation only under a drop read
    /// from Stop; a drop from the peak is left ungraded.
    func testTheOneMinuteTileCaptionFollowsTheReference() {
        XCTAssertNil(oneMinuteHRRCaption(walk.shown(from: .peak), bundle: LanguageManager.appBundle))
        XCTAssertEqual(oneMinuteHRRCaption(steady, bundle: LanguageManager.appBundle), "vagal reactivation")
        XCTAssertNil(oneMinuteHRRCaption(nil, bundle: LanguageManager.appBundle))
    }
}
