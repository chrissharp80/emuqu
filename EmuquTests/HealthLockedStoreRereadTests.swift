@testable import Emuqu
import HealthKit
import XCTest

/// A Health read that a locked store or a timeout left unanswered is not an
/// answer of none. The pulled-session backfill keeps such a session queued
/// for the next unlock, and the authorization probe leaves its denial flag
/// as it was instead of arming the banner.
final class HealthLockedStoreRereadTests: XCTestCase {
    // MARK: - Pulled-session sleep

    /// A locked store, a timeout or any other unanswered read keeps the
    /// pulled session queued.
    func testAnUnansweredSleepReadLeavesThePulledSessionQueued() {
        let unanswered: [any Error] = [
            HKError(.errorDatabaseInaccessible), HealthKitManager.HealthKitError.queryTimedOut("sleep"), URLError(.timedOut)
        ]
        for error in unanswered {
            XCTAssertTrue(PulledSleep.failed(with: error).isUnanswered, "\(error)")
        }
    }

    /// An error that answers as none is done with, as when Health has none.
    func testASleepReadAnsweredAsNoneIsDoneWith() {
        for error: any Error in [HKError(.errorAuthorizationDenied), HKError(.errorNoData)] {
            XCTAssertFalse(PulledSleep.failed(with: error).isUnanswered, "\(error)")
            XCTAssertNil(PulledSleep.failed(with: error).sleep)
        }
    }

    // MARK: - Authorization probe

    /// A count that went unanswered leaves the denial flag unchanged.
    func testAnUnansweredCountLeavesTheDenialFlagUnchanged() {
        XCTAssertNil(HealthKitAuthorization.inferredDenial(sleeps: .unanswered, hrvs: .counted(0)))
        XCTAssertNil(HealthKitAuthorization.inferredDenial(sleeps: .counted(0), hrvs: .unanswered))
    }

    /// Two empty answers still infer denial, and any sample clears it.
    func testAnsweredCountsDecideTheDenialFlag() {
        XCTAssertEqual(HealthKitAuthorization.inferredDenial(sleeps: .counted(0), hrvs: .counted(0)), true)
        XCTAssertEqual(HealthKitAuthorization.inferredDenial(sleeps: .counted(1), hrvs: .unanswered), false)
    }

    /// A locked store's error is unanswered; an authorization refusal answers
    /// the count with none.
    func testAProbeQueryErrorIsUnansweredUnlessItAnswersWithNone() {
        XCTAssertEqual(HealthKitAuthorization.probeCount(samples: nil, error: HKError(.errorDatabaseInaccessible)), .unanswered)
        XCTAssertEqual(HealthKitAuthorization.probeCount(samples: nil, error: HKError(.errorAuthorizationDenied)), .counted(0))
        XCTAssertEqual(HealthKitAuthorization.probeCount(samples: [], error: nil), .counted(0))
    }
}
