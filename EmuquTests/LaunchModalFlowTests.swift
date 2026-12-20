@testable import Emuqu
import XCTest

/// "Unlock Now" on the trial reminder swaps it straight for the paywall, and
/// the interrupted-recording check runs at no step of that swap, only once
/// the gate closes.
final class LaunchModalFlowTests: XCTestCase {
    func testUnlockOnTheTrialReminderGoesStraightToThePaywall() {
        var steps: [LaunchModal?] = [.trialReminder]
        steps.append(LaunchModalFlow.next(after: .trialUnlockTapped, from: .trialReminder))

        XCTAssertEqual(steps, [.trialReminder, .paywall])
        for (old, new) in zip(steps, steps.dropFirst()) {
            XCTAssertFalse(LaunchModalFlow.runsInterruptedCheck(from: old, to: new))
        }
    }

    func testUnlockLeavesAnyOtherModalAsItIs() {
        XCTAssertEqual(LaunchModalFlow.next(after: .trialUnlockTapped, from: .paywall), .paywall)
        XCTAssertNil(LaunchModalFlow.next(after: .trialUnlockTapped, from: nil))
    }

    func testTheInterruptedCheckRunsWhenTheGateCloses() {
        XCTAssertTrue(LaunchModalFlow.runsInterruptedCheck(from: .paywall, to: nil))
        XCTAssertTrue(LaunchModalFlow.runsInterruptedCheck(from: .trialReminder, to: nil))
        XCTAssertTrue(LaunchModalFlow.runsInterruptedCheck(from: .scoreArchitectureChange, to: nil))
        XCTAssertFalse(LaunchModalFlow.runsInterruptedCheck(from: .onboarding, to: nil))
        XCTAssertFalse(LaunchModalFlow.runsInterruptedCheck(from: nil, to: nil))
    }
}
