@testable import Emuqu
import SwiftUI
import XCTest

/// `ReviewPromptGate`: the dashboard asks for a rating only once its hero
/// ring has revealed a score, while the dashboard tab is selected and the app
/// is in the foreground, and only when `ReviewPromptPolicy` allows it.
final class ReviewPromptGateTests: XCTestCase {
    private func ask(score: Int? = 72, isActive: Bool = true, phase: ScenePhase = .active, allowed: Bool = true) -> Bool {
        ReviewPromptGate.shouldAsk(revealedScore: score, isActive: isActive, scenePhase: phase, policyAllows: allowed)
    }

    func testNoRevealedScoreDoesNotAsk() {
        XCTAssertFalse(ask(score: nil))
    }

    func testInactiveSceneDoesNotAsk() {
        XCTAssertFalse(ask(phase: .inactive))
        XCTAssertFalse(ask(phase: .background))
    }

    func testTabNotSelectedDoesNotAsk() {
        XCTAssertFalse(ask(isActive: false))
    }

    func testPolicyRefusalDoesNotAsk() {
        XCTAssertFalse(ask(allowed: false))
    }

    func testRevealedScoreWhileActiveAndAllowedAsks() {
        XCTAssertTrue(ask())
    }

    /// A loading ring reveals first and a scored ring after it: the revealed
    /// score goes from nil to 72, so the second reveal still asks. A one-shot
    /// "revealed" flag would have been used up by the loading ring.
    func testLoadingRevealThenScoredRevealStillAsks() {
        var revealedScore: Int?
        revealedScore = DashboardV2View.revealedScore(after: .loading, current: revealedScore)
        XCTAssertFalse(ask(score: revealedScore))
        revealedScore = DashboardV2View.revealedScore(after: .default(score: 72, verdict: .good), current: revealedScore)
        XCTAssertEqual(revealedScore, 72)
        XCTAssertTrue(ask(score: revealedScore))
    }
}
