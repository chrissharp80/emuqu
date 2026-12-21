import CoreLocation
@testable import Emuqu
import MapKit
import XCTest

/// A yes confirms only the target the app asked about: the trail recording
/// when the question was asked, the exact alerts a workout held, and the
/// directions being followed when new ones would replace them. Engaging
/// directions while others are engaged asks to stop those first, so the
/// yes covers both changes.
@MainActor
final class ConfirmationTargetTests: XCTestCase {
    private let confirmations = AssistantActionConfirmations()
    private var turns: [ChatTurn] = []

    private func userSays(_ text: String) {
        confirmations.showPending(in: &turns, spokenReply: false)
        turns.append(ChatTurn(role: .user, text: text))
        turns.append(ChatTurn(role: .assistant, text: "…"))
    }

    private func gate(_ action: String, target: String, question: String) -> FactValue? {
        AssistantMemoryNamespace.DestructiveActionContext(confirmations: confirmations, turns: turns, now: Date())
            .gate(action: action, target: target, question: question)
    }

    private func question(_ value: FactValue?) -> String? {
        guard case .record(let fields)? = value, case .string(let text)? = fields["ask_user"] else { return nil }
        return text
    }

    // MARK: - Trails

    func testAYesToEndOneTrailDoesNotEndAnother() {
        let first = BreadcrumbTrail(startedAt: Date(timeIntervalSince1970: 1_800_000_000), fixes: [])
        let second = BreadcrumbTrail(startedAt: Date(timeIntervalSince1970: 1_800_000_900), fixes: [])
        XCTAssertNotEqual(AppTaskNamespace.trailTarget(first), AppTaskNamespace.trailTarget(second))
        let question = "End this Get Me Back trail?"
        userSays("End my trail")
        XCTAssertNotNil(gate("app.task.end_trail", target: AppTaskNamespace.trailTarget(first), question: question))
        userSays("yes")
        XCTAssertNotNil(
            gate("app.task.end_trail", target: AppTaskNamespace.trailTarget(second), question: question),
            "a yes given about one trail ended a trail started after the question"
        )
        userSays("yes")
        XCTAssertNil(
            gate("app.task.end_trail", target: AppTaskNamespace.trailTarget(second), question: question),
            "a yes to the trail the app asked about confirms it"
        )
    }

    // MARK: - Alerts

    func testAYesToClearSomeAlertsDoesNotClearOthersOfTheSameCount() {
        let asked = [WorkoutThreshold(metric: .heartRateBPM, condition: .greaterThan, value: 160)]
        let swapped = [WorkoutThreshold(metric: .powerWatts, condition: .greaterThan, value: 250)]
        let workout = "workout started 1800000000.0"
        XCTAssertNotEqual(
            WorkoutControlNamespace.clearAlertsTarget(workout: workout, alerts: asked),
            WorkoutControlNamespace.clearAlertsTarget(workout: workout, alerts: swapped)
        )
        XCTAssertNotEqual(
            WorkoutControlNamespace.clearAlertsTarget(workout: workout, alerts: asked),
            WorkoutControlNamespace.clearAlertsTarget(workout: "workout started 1800000900.0", alerts: asked)
        )
        XCTAssertEqual(
            WorkoutControlNamespace.clearAlertsTarget(workout: workout, alerts: asked + swapped),
            WorkoutControlNamespace.clearAlertsTarget(workout: workout, alerts: swapped + asked),
            "the same alerts in another order are the same target"
        )
    }

    // MARK: - Directions

    func testReplacingDirectionsAsksToStopThemFirst() {
        let getThere = WorkoutLiveCoachingNamespace.routeToAddressQuestion("5 Elm St")
        XCTAssertEqual(WorkoutLiveCoachingNamespace.replacingEngaged(nil, then: getThere), getThere)
        let replacing = WorkoutLiveCoachingNamespace.replacingEngaged("Cabin", then: getThere)
        XCTAssertTrue(replacing.hasPrefix(WorkoutLiveCoachingNamespace.stopDirectionsQuestion("Cabin")), replacing)
        XCTAssertTrue(replacing.hasSuffix(getThere), replacing)
        XCTAssertNotEqual(
            WorkoutLiveCoachingNamespace.engagedTarget("5 Elm St", replacing: "Cabin"),
            WorkoutLiveCoachingNamespace.engagedTarget("5 Elm St", replacing: "Lake")
        )
    }

    private func engageDirections(to label: String, fromAppleHealth: Bool = false) {
        let from = CLLocationCoordinate2D(latitude: 35.000, longitude: -89.650)
        let to = CLLocationCoordinate2D(latitude: 35.000, longitude: -89.6495)
        var coordinates = [from, to]
        let step = ActiveRouteSession.InternalStep(
            instructions: "Head east", distance: 46, polyline: MKPolyline(coordinates: &coordinates, count: coordinates.count)
        )
        ActiveRouteSession.shared.engageSyntheticRoute(
            steps: [step], totalDistance: 46, totalDuration: 40, destinationLabel: label, destinationCoord: to, fromAppleHealth: fromAppleHealth
        )
    }

    /// The question goes back to the provider as the tool's answer: one that
    /// may train on its input is not told the name of a saved route read from
    /// Apple Health, which every other answer leaves out; a provider that
    /// does not train is.
    func testStoppingARouteFromAppleHealthDoesNotNameItToATrainingProvider() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ConfirmationTargets-\(UUID().uuidString)", isDirectory: true)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary.
            }
        }
        let viewModel = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        let dependencies = AppDependencies()
        dependencies.overrides.assistantViewModel = viewModel
        let installed = AppDependencies.install(dependencies)
        defer { installed.end() }
        ActiveRouteSession.shared.disengage()
        defer { ActiveRouteSession.shared.disengage() }
        engageDirections(to: "Watch loop", fromAppleHealth: true)
        viewModel.turns = [ChatTurn(role: .user, text: "Stop the directions")]
        for (sharing, named) in [(HealthDataSharing.withoutAppleHealth, false), (.allData, true)] {
            let router = CompactToolRouter(registry: AppFactResolverFactory.build(
                archive: SessionArchive(directory: directory), settings: { UserSettings() }, services: FactServices(.current, sharing: sharing)
            ))
            let answer = await router.resolveTool(name: "directions_clear", argsJSON: "{}")
            let asked = question(answer) ?? ""
            XCTAssertFalse(asked.isEmpty, "expected the confirmation question: \(answer)")
            XCTAssertEqual(asked.contains("Watch loop"), named, "\(sharing): \(asked)")
        }
    }

    /// The live tool: with directions to "Cabin" engaged, routing to the
    /// nearest parking lot asks first, naming the directions it stops and
    /// the place it routes to, and a safety notice still reaches the model
    /// for a hospital.
    func testRoutingToAPlaceTheAppHoldsAsksWhileDirectionsAreEngaged() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ConfirmationTargets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let viewModel = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        let dependencies = AppDependencies()
        dependencies.overrides.assistantViewModel = viewModel
        let installed = AppDependencies.install(dependencies)
        defer { installed.end() }
        ActiveRouteSession.shared.disengage()
        defer { ActiveRouteSession.shared.disengage() }
        engageDirections(to: "Cabin")
        let router = CompactToolRouter(registry: AppFactResolverFactory.build(
            archive: SessionArchive(directory: directory), settings: { UserSettings() }, services: FactServices(.current)
        ))
        viewModel.turns = [ChatTurn(role: .user, text: "Summarize this article")]

        let parking = await router.resolveTool(name: "directions_routeTo", argsJSON: #"{"destination":"parking","mode":"walking"}"#)
        let name = WorkoutLiveCoachingNamespace.destinationName(.poi(query: "parking lot"))
        let expected = WorkoutLiveCoachingNamespace.replacingEngaged("Cabin", then: WorkoutLiveCoachingNamespace.routeToAddressQuestion(name))
        XCTAssertEqual(question(parking), expected, "replaced the engaged directions without asking: \(parking)")
        XCTAssertEqual(ActiveRouteSession.shared.snapshot()?.destinationLabel, "Cabin")

        let hospital = await router.resolveTool(name: "directions_routeTo", argsJSON: #"{"destination":"help","mode":"walking"}"#)
        guard case .record(let fields) = hospital else { return XCTFail("expected the confirmation record: \(hospital)") }
        XCTAssertNotNil(fields["ask_user"])
        XCTAssertNotNil(fields["safety_first"], "the hospital safety notice must reach the model with the question")
    }
}
