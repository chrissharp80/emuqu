@testable import Emuqu
import Foundation
import XCTest

/// The Apple turn's prefix is measured with the device model's count when it
/// answers, and with the estimate when the count throws.
final class PrefixTokenCounterTests: XCTestCase {
    private struct CountFailed: Error {}

    private static let tools = [ToolSpec(name: "get_sleep", description: "Sleep", inputSchema: .init(properties: [:], required: []))]

    func testTextUsesTheModelCount() async {
        let counter = PrefixTokenCounter(countText: { _ in 42 }, countTools: { _ in 7 })
        let tokens = await counter.tokens(of: "How did I sleep?", part: "question")
        XCTAssertEqual(tokens, 42)
    }

    func testThrowingTextCountFallsBackToTheEstimate() async {
        let counter = PrefixTokenCounter(countText: { _ in throw CountFailed() }, countTools: { _ in throw CountFailed() })
        let text = "How did I sleep last night?"
        let tokens = await counter.tokens(of: text, part: "question")
        XCTAssertEqual(tokens, AppleContextCompactor.estimateTokens(text))
    }

    func testToolsUseTheModelCount() async {
        let counter = PrefixTokenCounter(countText: { _ in 0 }, countTools: { _ in 7 })
        let tokens = await counter.tokens(of: Self.tools, estimate: 99)
        XCTAssertEqual(tokens, 7)
    }

    func testThrowingToolCountFallsBackToTheEstimate() async {
        let counter = PrefixTokenCounter(countText: { _ in 0 }, countTools: { _ in throw CountFailed() })
        let tokens = await counter.tokens(of: Self.tools, estimate: 99)
        XCTAssertEqual(tokens, 99)
    }

    func testNoToolsTakeNoTokens() async {
        let counter = PrefixTokenCounter(countText: { _ in 0 }, countTools: { _ in 7 })
        let tokens = await counter.tokens(of: [], estimate: 0)
        XCTAssertEqual(tokens, 0)
    }
}
