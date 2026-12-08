@testable import Emuqu
import XCTest

/// General questions to Apple's model are answered from the Help Center's text.
@MainActor
final class HelpPassageTests: XCTestCase {
    func testAQuestionFindsItsArticle() throws {
        XCTAssertTrue(try XCTUnwrap(HelpPassage.passage(for: "how much deep sleep do adults need")).contains("Deep"))
        XCTAssertTrue(try XCTUnwrap(HelpPassage.passage(for: "how do i export my data")).contains("Export"))
        XCTAssertNil(HelpPassage.passage(for: "start a run"))
        XCTAssertNil(HelpPassage.passage(for: "what's the capital of france"))
    }

    func testOnlyAnAnswerFromTheTextIsShown() {
        let text = "Deep sleep makes up about 20% of total sleep."
        XCTAssertTrue(HelpPassage.supports("About 20% of your sleep.", passage: text))
        XCTAssertFalse(HelpPassage.supports("Adults need 6 to 8 hours.", passage: text))
        XCTAssertFalse(HelpPassage.supports("NOT IN HELP.", passage: text))
        XCTAssertFalse(HelpPassage.supports("", passage: text))
    }
}
