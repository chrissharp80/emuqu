@testable import Emuqu
#if canImport(FoundationModels)
    import FoundationModels
#endif
import os
import XCTest

/// A tool call's arguments reach the tool as the object of its parameters,
/// or come back to the model as an error: never as a call with no arguments,
/// which a read tool would answer with its default as if that were asked.
@MainActor
final class ToolArgumentTests: XCTestCase {
    private func makeRegistry() -> FactResolverRegistry {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ToolArgumentTests-\(UUID().uuidString)", isDirectory: true)
        return AppFactResolverFactory.build(archive: SessionArchive(directory: directory), settings: { UserSettings() }, services: FactServices(.current))
    }

    // MARK: Arguments that are not an object

    func testArgumentsThatAreNotAnObjectAreRefused() throws {
        XCTAssertNil(CompactToolRouter.argumentRefusal("", tool: "get_recovery"), "empty arguments are no arguments")
        XCTAssertNil(CompactToolRouter.argumentRefusal(#"{"which":"trend"}}"#, tool: "get_recovery"), "an object a stray brace follows is kept")
        let refusal = try XCTUnwrap(CompactToolRouter.argumentRefusal(#"{"which": "trend""#, tool: "get_recovery"))
        guard case let .missing(.invalidParameter, detail) = refusal else { return XCTFail("expected invalidParameter, got \(refusal)") }
        XCTAssertTrue(detail?.contains("JSON object") == true, detail ?? "nil")
        XCTAssertFalse(detail?.contains("trend") == true, "the refusal repeats the model's text")
    }

    /// An action called with text instead of its parameters gets the refusal,
    /// not a run with no arguments.
    func testAnActionCalledWithTextIsRefused() async {
        let value = await CompactToolRouter(registry: makeRegistry()).resolveTool(name: "assistant_memory_add", argsJSON: "remember that I run")
        guard case let .missing(.invalidParameter, detail) = value else { return XCTFail("expected invalidParameter, got \(value)") }
        XCTAssertTrue(detail?.contains("takes a JSON object") == true, detail ?? "nil")
    }

    /// A read tool's bare value still fills its main option first
    /// (`normalizedArgs`), so it is not refused.
    func testABareReadValueIsNotRefused() async {
        let value = await CompactToolRouter(registry: makeRegistry()).resolveTool(name: "get_recovery", argsJSON: "trend")
        if case let .missing(_, detail) = value {
            XCTAssertFalse(detail?.contains("takes a JSON object") == true, detail ?? "nil")
        }
    }

    // MARK: Gemini's replay

    /// Gemini's history replays what each call sent: arguments that are no
    /// object are kept as their text, never replayed as an empty object.
    func testGeminiReplaysUnreadableArgumentsAsSent() throws {
        let garbled = ToolExchange(toolUseID: "call-1", toolName: "get_recovery", inputJSON: "trend please", resultJSON: "{}")
        let replayedBody = try JSONEncoder().encode(GeminiProvider.toolRoundContents([garbled]))
        let replayed = try XCTUnwrap(String(bytes: replayedBody, encoding: .utf8))
        XCTAssertTrue(replayed.contains(#""\#(GeminiProvider.unparsedArgumentsKey)":"trend please""#), replayed)
        let doubled = ToolExchange(toolUseID: "call-2", toolName: "get_recovery", inputJSON: #"{"which":"trend"}}"#, resultJSON: "{}")
        let keptBody = try JSONEncoder().encode(GeminiProvider.toolRoundContents([doubled]))
        let kept = try XCTUnwrap(String(bytes: keptBody, encoding: .utf8))
        XCTAssertTrue(kept.contains(#""which":"trend""#), kept)
    }

    // MARK: Apple's typed arguments

    #if canImport(FoundationModels)
        /// Every tool any model is offered makes a schema Apple's guided
        /// generation can hold a call to; a tool that made none would be
        /// left out of Apple's session.
        func testEveryToolMakesAnAppleSchema() {
            guard #available(iOS 26, *) else { return }
            for spec in CompactToolRouter.schema(registry: makeRegistry()) {
                XCTAssertNoThrow(try AppleToolSchema.generationSchema(for: spec), spec.name)
            }
        }

        /// The schema names each parameter the tool takes.
        func testAppleSchemaNamesTheToolsParameters() throws {
            guard #available(iOS 26, *) else { return }
            let spec = try XCTUnwrap(CompactToolRouter.readTools().first { $0.name == "get_recovery" })
            let schema = try AppleToolSchema.generationSchema(for: spec).debugDescription
            for name in spec.inputSchema.properties.keys {
                XCTAssertTrue(schema.contains(name), "\(name) is not in \(schema)")
            }
        }

        /// The generated arguments reach the handler as the JSON object of
        /// the tool's parameters, as a cloud provider's call does.
        func testAppleToolArgumentsReachTheHandlerAsTheirObject() async throws {
            guard #available(iOS 26, *) else { return }
            let spec = ToolSpec(
                name: "get_recovery", description: "",
                inputSchema: ToolSpec.InputSchema(properties: ["which": ToolSpec.Property(type: "string", description: "")], required: ["which"])
            )
            let seen = OSAllocatedUnfairLock<String?>(initialState: nil)
            let wrapped = AppleToolCatalog.wrap(spec) { json in
                seen.withLock { $0 = json }
                return ""
            }
            let tool = try XCTUnwrap(wrapped as? AppleToolAdapter)
            _ = try await tool.call(arguments: GeneratedContent(json: #"{"which":"trend"}"#))
            let received = try XCTUnwrap(seen.withLock { $0 })
            XCTAssertEqual(FactResolverRegistry.stringArgs(fromJSON: received), ["which": "trend"])
        }
    #endif
}
