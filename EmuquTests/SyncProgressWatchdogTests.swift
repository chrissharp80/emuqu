@testable import Emuqu
import XCTest

/// The sync watchdog sleeps to its deadline instead of waking on a fixed
/// tick: with progress at t = 100 and `stuckAfter` = 120, it wakes at 120
/// (progress since, so it sleeps on to 220) and fires at 220, after two sleeps.
final class SyncProgressWatchdogTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheWatchdogFiresAtTheDeadlineAfterTwoSleeps() {
        let progressAt = start.addingTimeInterval(100)
        var now = start
        var sleeps = 0
        while let wait = CloudKitSyncManager.secondsUntilStall(
            now: now, lastProgress: now >= progressAt ? progressAt : start, stuckAfter: 120
        ) {
            sleeps += 1
            now = now.addingTimeInterval(wait)
        }

        XCTAssertEqual(sleeps, 2)
        XCTAssertEqual(now.timeIntervalSince(start), 220, accuracy: 0.001)
    }

    func testNoWaitIsLeftOnceProgressHasBeenSilentForTheWholeSpan() {
        XCTAssertNil(CloudKitSyncManager.secondsUntilStall(now: start.addingTimeInterval(120), lastProgress: start, stuckAfter: 120))
        XCTAssertEqual(
            CloudKitSyncManager.secondsUntilStall(now: start.addingTimeInterval(30), lastProgress: start, stuckAfter: 120) ?? 0,
            90, accuracy: 0.001
        )
    }
}
