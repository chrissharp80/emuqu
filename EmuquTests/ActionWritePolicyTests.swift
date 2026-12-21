@testable import Emuqu
import XCTest

/// Every model-callable action declares how its changes reach the user's data
/// (`ActionWritePolicy`). These tests hold the declarations to what the
/// action tools do: the operations that change something without the user's
/// confirmation are listed here by name, so adding one is a visible decision,
/// and an operation an action does not declare never runs.
@MainActor
final class ActionWritePolicyTests: XCTestCase {

    /// An empty archive of the test's own, removed in `tearDown`: the host's
    /// archive and settings are not read.
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ActionWritePolicyTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() async throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that built no archive left no directory.
        }
        try await super.tearDown()
    }

    /// A registry over an empty archive and default settings; the tests
    /// check its schema, which neither changes.
    private func makeRegistry() -> FactResolverRegistry {
        AppFactResolverFactory.build(
            archive: SessionArchive(directory: directory),
            settings: { UserSettings() },
            services: FactServices(.current)
        )
    }

    /// The only operations that change something without asking, each for
    /// the reason its action states.
    private static let unconfirmedOperations: Set<String> = [
        "assistant.email.compose",
        "workout.control pause", "workout.control resume", "workout.control unmute_coach",
        "app.task start_trail", "app.task open_report",
        "directions.routeTo origin", "directions.routeTo start", "directions.routeTo where i started",
        "directions.routeTo trailhead", "directions.routeTo home", "directions.routeTo parking",
        "directions.routeTo park", "directions.routeTo help", "directions.routeTo police", "directions.routeTo fire",
        "directions.routeTo parking lot", "directions.routeTo hospital", "directions.routeTo medical", "directions.routeTo emergency",
        "directions.routeTo er", "directions.routeTo police station", "directions.routeTo fire station"
    ]

    /// Every action in the catalog, with its policy and everything it tells
    /// the model: its description and its parameters' descriptions.
    private func actions() -> [(key: String, writes: ActionWritePolicy, description: String)] {
        makeRegistry().namespaces.flatMap(\.entries).compactMap { entry in
            guard case let .action(key, description, parameters, writes, _, _) = entry else { return nil }
            return (key, writes, ([description] + parameters.map(\.description)).joined(separator: "\n"))
        }
    }

    func testTheUnconfirmedOperationsAreExactlyTheListedOnes() {
        var unconfirmed: Set<String> = []
        for action in actions() {
            for (operation, write) in action.writes.operations {
                guard case let .unconfirmed(reason) = write else { continue }
                XCTAssertFalse(reason.isEmpty, "\(action.key) \(operation) runs unconfirmed without saying why")
                unconfirmed.insert(operation.isEmpty ? action.key : "\(action.key) \(operation)")
            }
        }
        XCTAssertEqual(unconfirmed, Self.unconfirmedOperations)
    }

    /// The workout writes a road name or a web result could steer mid-run,
    /// and the session edits, are confirmed.
    func testTheMidWorkoutAndSessionWritesAreConfirmed() throws {
        let byKey = Dictionary(actions().map { ($0.key, $0.writes) }, uniquingKeysWith: { first, _ in first })
        let workout = try XCTUnwrap(byKey["workout.control"])
        for operation in ["mute_coach", "add_alert", "clear_alerts"] {
            XCTAssertEqual(workout.write(for: ["do": operation]), .confirmed, operation)
        }
        let task = try XCTUnwrap(byKey["app.task"])
        for operation in ["end_trail", "discard_trail", "delete_route", "import_health_workout", "download_strap_recording"] {
            XCTAssertEqual(task.write(for: ["do": operation]), .confirmed, operation)
        }
        for key in ["session.edit", "directions.clear", "routes.library.engage"] {
            XCTAssertEqual(try XCTUnwrap(byKey[key]).write(for: [:]), .confirmed, key)
        }
    }

    /// A yes to downloading the strap's recording is bound to what the strap
    /// showed when the app asked: another strap, a recording that started or
    /// stopped, or a different stored recording asks again.
    func testAStrapDownloadYesIsBoundToTheStrapsState() {
        let started = Date(timeIntervalSince1970: 1_790_000_000)
        let asked = AppTaskStrap.strapTarget(strap: "H10 A", recordingNow: true, holdsRecording: false, recordingStarted: nil)
        XCTAssertNotEqual(asked, AppTaskStrap.strapTarget(strap: "H10 A", recordingNow: false, holdsRecording: true, recordingStarted: started))
        XCTAssertNotEqual(asked, AppTaskStrap.strapTarget(strap: "H10 B", recordingNow: true, holdsRecording: false, recordingStarted: nil))
        XCTAssertNotEqual(
            AppTaskStrap.strapTarget(strap: "H10 A", recordingNow: false, holdsRecording: true, recordingStarted: started),
            AppTaskStrap.strapTarget(strap: "H10 A", recordingNow: false, holdsRecording: true, recordingStarted: started.addingTimeInterval(3_600))
        )
        XCTAssertEqual(asked, AppTaskStrap.strapTarget(strap: "H10 A", recordingNow: true, holdsRecording: false, recordingStarted: nil))
    }

    /// Every destination the route resolver takes is one the write policy
    /// declares, so "route me to the hospital" is never refused as an
    /// undeclared operation.
    func testEveryRouteDestinationIsDeclared() {
        for key in WorkoutLiveCoachingNamespace.routeToPlaces.keys {
            XCTAssertNotNil(WorkoutLiveCoachingNamespace.directionsRouteToWrites.write(for: ["destination": key]), key)
        }
        XCTAssertEqual(WorkoutLiveCoachingNamespace.directionsRouteToWrites.write(for: ["destination": "hospital"]),
                       WorkoutLiveCoachingNamespace.directionsRouteToWrites.write(for: ["destination": "help"]))
        XCTAssertEqual(WorkoutLiveCoachingNamespace.directionsRouteToWrites.write(for: ["destination": "address"]), .confirmed)
    }

    /// Every operation a policy names is one the action tells the model
    /// about, so the table and the tool cannot drift apart.
    func testEveryDeclaredOperationIsOneTheToolAdvertises() {
        for action in actions() {
            guard case let .byOperation(_, writes) = action.writes else { continue }
            for operation in writes.keys {
                XCTAssertTrue(action.description.contains("'\(operation)'"), "\(action.key) declares '\(operation)' but its description never names it")
            }
        }
    }

    func testAnOperationTheActionDoesNotDeclareNeverRuns() async {
        let counter = ToolRunCounter()
        let registry = FactResolverRegistry { Date() }
        registry.register(PolicyProbeNamespace(counter: counter))

        let refused = await registry.resolveTool(name: "probe_run", argsJSON: #"{"do":"wipe"}"#)
        guard case .missing(.invalidParameter, _) = refused else { return XCTFail("an undeclared operation ran: \(refused)") }
        XCTAssertEqual(counter.runs, 0)

        _ = await registry.resolveTool(name: "probe_run", argsJSON: #"{"do":"read"}"#)
        XCTAssertEqual(counter.runs, 1)
    }

    func testOnlyAMissingValueOrAnUnchangedRecordClaimsNoChange() {
        XCTAssertFalse(ConfirmationAudit.claimsChange(.missing(reason: .notRecorded, detail: "none")))
        XCTAssertFalse(ConfirmationAudit.claimsChange(ConfirmationAudit.unchanged("nothing to clear")))
        XCTAssertTrue(ConfirmationAudit.claimsChange(.record(["done": .string("cleared")])))
        XCTAssertTrue(ConfirmationAudit.claimsChange(.string("ran")))
    }
}

/// One action with a read operation and nothing else declared.
private struct PolicyProbeNamespace: FactNamespaceResolver {
    let counter: ToolRunCounter
    var namespace: String { "probe" }

    var entries: [FactEntry] {
        let counter = counter
        return [.action(
            key: "probe.run", description: "test", parameters: [ActionParam("do", "'read'")],
            writes: .byOperation(selector: "do", ["read": .readOnly])
        ) { _ in counter.run() }]
    }
}
