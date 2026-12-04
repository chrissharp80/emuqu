@testable import Emuqu
import XCTest

/// Where a finished night goes before its score is shown.
///
/// The morning feeling is asked before the score is first seen, so the answer
/// is not anchored to the number (the user's manual, "Pre-score prompt"). A
/// night accepted straight onto the Dashboard shows the score first.
@MainActor
final class MorningRouteTests: XCTestCase {
    private func night(type: SessionType = .overnight, scored: Bool = true, feeling: Int? = nil) -> HRVSession {
        let start = Date().addingTimeInterval(-8 * 3600)
        var session = HRVSession(startDate: start, sessionType: type)
        session.analysisResult = scored ? FloEvalSeeder.analysis(rmssd: 45, sdnn: 50, meanHR: 55, at: start) : nil
        session.morningFeeling = feeling
        return session
    }

    private func route(_ session: HRVSession, needsAcceptance: Bool = true, ask: RecordView.MorningFeelingAsk? = nil) -> RecordView.MorningRoute {
        RecordView.morningRoute(needsAcceptance: needsAcceptance, session: session, ask: ask)
    }

    private let good = PreScorePromptView.Answers(feeling: .good)

    /// A night with no feeling yet asks it before its score is shown.
    func testANightWithNoFeelingAsksItBeforeTheScore() {
        XCTAssertEqual(route(night()), .askFeelingFirst)
        XCTAssertEqual(route(night(type: .nap)), .askFeelingFirst)
    }

    /// A night whose feeling is already given goes straight to its score.
    func testANightWithAFeelingIsAcceptedAndShown() {
        XCTAssertEqual(route(night(feeling: 4)), .acceptAndShow)
    }

    /// The feeling asked at the Stop and answered, or skipped, while the
    /// night was analysed lets the ready night go to its score.
    func testAnAnswerGivenAtTheStopShowsTheScoreWhenTheNightIsReady() {
        let session = night()
        XCTAssertEqual(route(session, ask: .answered(good, nightId: session.id)), .acceptAndShow)
        XCTAssertEqual(route(session, ask: .answered(.init(feeling: nil), nightId: session.id)), .acceptAndShow, "a skip")
    }

    /// While the question is still on screen, the ready night waits for it.
    func testAReadyNightWaitsForTheQuestionOnScreen() {
        let session = night()
        XCTAssertEqual(route(session, ask: .asking(nightId: session.id)), .none)
    }

    /// An answer given for another night is not this night's: it is asked.
    func testAnAnswerForAnotherNightDoesNotCount() {
        XCTAssertEqual(route(night(), ask: .answered(good, nightId: UUID())), .askFeelingFirst)
    }

    /// Nothing happens without a scored night or nap waiting.
    func testNothingRoutesOutsideAScoredNightAwaitingAcceptance() {
        XCTAssertEqual(route(night(), needsAcceptance: false), .none)
        XCTAssertEqual(route(night(scored: false)), .none)
        XCTAssertEqual(route(night(type: .quick)), .none)
    }
}
