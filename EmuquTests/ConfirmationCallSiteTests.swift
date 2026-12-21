import CoreLocation
@testable import Emuqu
import MapKit
import XCTest

/// Each confirmed action, called through the model's tool as the chat calls
/// it: the app asks, the user says yes, and by the time the call comes back
/// the thing asked about has changed (another trail, another workout, other
/// alerts, other directions). The yes must not apply to it; the app asks
/// again, and a yes to that question goes through.
@MainActor
final class ConfirmationCallSiteTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ConfirmationCallSiteTests-\(UUID().uuidString)", isDirectory: true)
    /// Replaced in `tearDown`, which drops the overrides this test set (the
    /// view model, the recorder, the workout track backups in `directory`): XCTest keeps every test case to the end of
    /// the run.
    private var dependencies = AppDependencies()
    private var installed: AppDependencies.InstalledScope?
    private let ownedViewModel = TestOwned<AssistantViewModel>()
    private var viewModel: AssistantViewModel {
        ownedViewModel {
            AssistantViewModel(
                services: ChatServices(.current),
                store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
                factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
            )
        }
    }
    private lazy var router = CompactToolRouter(registry: AppFactResolverFactory.build(
        archive: SessionArchive(directory: directory.appendingPathComponent("archive", isDirectory: true)),
        settings: { UserSettings() }, services: FactServices(.current)
    ))

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        dependencies.overrides.assistantViewModel = viewModel
        dependencies.overrides.workoutTrackBackup = TestCollectorStores.workoutTrackBackup(in: directory)
        installed = AppDependencies.install(dependencies)
        ActiveRouteSession.shared.disengage()
    }

    override func tearDown() async throws {
        defer { ownedViewModel.release() }
        defer { ownedCollector.release() }
        ActiveRouteSession.shared.disengage()
        installed?.end()
        dependencies = AppDependencies()
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    // MARK: - The chat around the calls

    private func userSays(_ text: String) {
        viewModel.turns.append(ChatTurn(role: .user, text: text))
    }

    /// The reply ends with the app's question under it, and the user answers.
    private func userAnswers(_ text: String) {
        viewModel.turns.append(ChatTurn(role: .assistant, text: "…"))
        viewModel.actionConfirmations.showPending(in: &viewModel.turns, spokenReply: false)
        userSays(text)
    }

    private func call(_ tool: String, _ args: String) async -> FactValue {
        await router.resolveTool(name: tool, argsJSON: args)
    }

    private func asks(_ value: FactValue) -> Bool {
        guard case .record(let fields) = value, case .string("confirmation_required")? = fields["status"] else { return false }
        return true
    }

    private func question(_ value: FactValue) -> String? {
        guard case .record(let fields) = value, case .string(let text)? = fields["ask_user"] else { return nil }
        return text
    }

    /// Asks once, takes a yes, runs `change`, and returns the call made then
    /// and the call made after a yes to the question it asks.
    private func askThenChange(
        _ tool: String, _ args: String, request: String, change: () -> Void
    ) async -> (afterChange: FactValue, afterSecondYes: FactValue) {
        userSays(request)
        let first = await call(tool, args)
        XCTAssertTrue(asks(first), "the first call did not ask: \(first)")
        userAnswers("yes")
        change()
        let afterChange = await call(tool, args)
        userAnswers("yes")
        return (afterChange, await call(tool, args))
    }

    // MARK: - Get Me Back trails

    /// Puts a recorder holding `trail` in place, as after a launch that
    /// restored it.
    private func recordTrail(startedAt start: Date) {
        let store = BreadcrumbStore(fileURL: directory.appendingPathComponent("\(UUID().uuidString)/Breadcrumbs/active.json"))
        store.save(BreadcrumbTrail(startedAt: start, fixes: []))
        dependencies.overrides.breadcrumbStore = store
        dependencies.overrides.breadcrumbRecorder = BreadcrumbRecorder(services: BreadcrumbServices(dependencies))
    }

    func testAYesToEndATrailDoesNotEndOneStartedSince() async {
        recordTrail(startedAt: Date().addingTimeInterval(-3 * 86_400))
        let result = await askThenChange("app_task", #"{"do":"end_trail"}"#, request: "End my trail") {
            recordTrail(startedAt: Date().addingTimeInterval(-2 * 86_400))
        }
        XCTAssertTrue(asks(result.afterChange), "a yes about one trail ended another: \(result.afterChange)")
        XCTAssertFalse(asks(result.afterSecondYes), "a yes to the trail asked about must go through")
    }

    func testAYesToDiscardATrailDoesNotDiscardOneStartedSince() async {
        recordTrail(startedAt: Date().addingTimeInterval(-3 * 86_400))
        let result = await askThenChange("app_task", #"{"do":"discard_trail"}"#, request: "Discard my trail") {
            recordTrail(startedAt: Date().addingTimeInterval(-2 * 86_400))
        }
        XCTAssertTrue(asks(result.afterChange), "a yes about one trail discarded another: \(result.afterChange)")
        XCTAssertFalse(asks(result.afterSecondYes), "a yes to the trail asked about must go through")
    }

    // MARK: - Workout controls

    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector {
            RRCollector(
                polarManager: PolarManager(), healthKit: HealthKitManager.forTests(),
                archive: SessionArchive(directory: directory.appendingPathComponent("collector", isDirectory: true)),
                rawBackup: TestCollectorStores.rawBackup(in: directory.appendingPathComponent("collector", isDirectory: true)),
                baselineTracker: TestCollectorStores.baselineTracker(in: directory.appendingPathComponent("collector", isDirectory: true)),
                settingsManager: AppDependencies.current.app.settingsManager,
                services: CollectorServices(.current)
            )
        }
    }

    /// A recorder in a recording workout started at `start`, holding `alerts`.
    private func recordWorkout(startedAt start: Date, alerts: [WorkoutThreshold] = []) -> WorkoutRecorder {
        let recorder = WorkoutRecorder(core: collector.recordingCore, conversation: VoiceConversationController.shared, services: WorkoutServices(.current))
        var session = HRVSession(sessionType: .workout)
        session.workoutMetadata = WorkoutMetadata(sport: .run)
        recorder.lifecycle.currentSession = session
        recorder.lifecycle.sessionStartDate = start
        recorder.lifecycle.phase = .recording
        recorder.coaching.thresholds = WorkoutThresholdWatch(thresholds: alerts)
        let box = RecorderBox(services: WorkoutServices(.current))
        box.recorder = recorder
        dependencies.overrides.recorderBox = box
        return recorder
    }

    func testAYesToMuteOneWorkoutDoesNotMuteTheNext() async {
        _ = recordWorkout(startedAt: Date().addingTimeInterval(-1_800))
        var next: WorkoutRecorder?
        let result = await askThenChange("workout_control", #"{"do":"mute_coach"}"#, request: "Mute the coach") {
            next = recordWorkout(startedAt: Date().addingTimeInterval(-60))
        }
        XCTAssertTrue(asks(result.afterChange), "a yes about one workout muted another: \(result.afterChange)")
        XCTAssertEqual(next?.voiceCoach.isMuted, true, "a yes to the workout asked about must mute it")
    }

    func testAYesToAnAlertOnOneWorkoutDoesNotAddItToTheNext() async {
        _ = recordWorkout(startedAt: Date().addingTimeInterval(-1_800))
        var next: WorkoutRecorder?
        let args = #"{"do":"add_alert","alert":"keep my heart rate under 150"}"#
        let result = await askThenChange("workout_control", args, request: "Keep my heart rate under 150") {
            next = recordWorkout(startedAt: Date().addingTimeInterval(-60))
        }
        XCTAssertTrue(asks(result.afterChange), "a yes about one workout added an alert to another: \(result.afterChange)")
        XCTAssertEqual(next?.coaching.thresholds.thresholds.count, 1, "a yes to the workout asked about must add the alert")
    }

    func testAYesToClearSomeAlertsDoesNotClearOthersOfTheSameCount() async {
        let start = Date().addingTimeInterval(-1_800)
        let recorder = recordWorkout(startedAt: start, alerts: [WorkoutThreshold(metric: .heartRateBPM, condition: .greaterThan, value: 160)])
        let swapped = [WorkoutThreshold(metric: .powerWatts, condition: .greaterThan, value: 250)]
        let result = await askThenChange("workout_control", #"{"do":"clear_alerts"}"#, request: "Clear my alerts") {
            recorder.coaching.thresholds = WorkoutThresholdWatch(thresholds: swapped)
        }
        XCTAssertTrue(asks(result.afterChange), "a yes to clear one alert cleared another: \(result.afterChange)")
        XCTAssertTrue(recorder.coaching.thresholds.thresholds.isEmpty, "a yes to the alerts asked about must clear them")
    }

    // MARK: - Saved routes

    private func engageDirections(to label: String) {
        let from = CLLocationCoordinate2D(latitude: 35.000, longitude: -89.650)
        let to = CLLocationCoordinate2D(latitude: 35.000, longitude: -89.6495)
        var coordinates = [from, to]
        let step = ActiveRouteSession.InternalStep(
            instructions: "Head east", distance: 46, polyline: MKPolyline(coordinates: &coordinates, count: coordinates.count)
        )
        ActiveRouteSession.shared.engageSyntheticRoute(steps: [step], totalDistance: 46, totalDuration: 40, destinationLabel: label, destinationCoord: to)
    }

    /// A saved route called "Lake Loop" and a fresh location fix to follow it from.
    private func savedRouteAndFix() throws {
        let fixes = (0 ..< 3).map { index in
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 35.0 + Double(index) * 0.001, longitude: -89.65), altitude: 80,
                horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date().addingTimeInterval(Double(index - 3) * 60)
            )
        }
        let routes = SavedRouteStore(storeURL: directory.appendingPathComponent("saved_routes.json"))
        _ = routes.add(SavedRoute(
            id: UUID(), name: "Lake Loop", createdAt: Date(), sport: .walk, encodedPolyline: try XCTUnwrap(WorkoutAnalyzer.encodePolyline(track: fixes)),
            totalDistanceMeters: 222, totalAscentMeters: 0, totalDescentMeters: 0, climbCount: 0
        ))
        dependencies.overrides.savedRouteStore = routes
        let container = dependencies
        let ambient = AmbientLocationService { container.location.roadGeocodingService }
        ambient.record(CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 35.0, longitude: -89.65), altitude: 80,
            horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()
        ))
        dependencies.overrides.ambientLocationService = ambient
    }

    /// Following a saved route replaces the directions engaged: the question
    /// asks to stop them first, and a yes given while other directions were
    /// engaged asks again.
    func testFollowingASavedRouteAsksToStopTheDirectionsItReplaces() async throws {
        try savedRouteAndFix()
        engageDirections(to: "Cabin")
        userSays("Follow Lake Loop")
        let first = await call("routes_library_engage", #"{"name":"Lake Loop"}"#)
        let follow = String(localized: "Follow your saved route “\("Lake Loop")” from here?", bundle: LanguageManager.appBundle)
        XCTAssertEqual(question(first), WorkoutLiveCoachingNamespace.replacingEngaged("Cabin", then: follow))
        userAnswers("yes")
        engageDirections(to: "Lake")
        let afterChange = await call("routes_library_engage", #"{"name":"Lake Loop"}"#)
        XCTAssertEqual(question(afterChange), WorkoutLiveCoachingNamespace.replacingEngaged("Lake", then: follow))
        XCTAssertEqual(ActiveRouteSession.shared.snapshot()?.destinationLabel, "Lake", "a yes about other directions replaced these")
    }
}
