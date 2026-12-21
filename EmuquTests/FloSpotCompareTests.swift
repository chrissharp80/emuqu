import CoreLocation
@testable import Emuqu
import XCTest

/// "How am I doing on this hill compared to last time?" has an answer in the
/// app: the pace, HR and altitude each past GPS workout had at that spot.
/// Every provider sees only the compact tools and the system prompt, so the
/// answer exists for the model only if those name it and route to it.
@MainActor
final class FloSpotCompareTests: XCTestCase {
    private let hill = CLLocationCoordinate2D(latitude: 39.781, longitude: -89.652)

    // MARK: - What the model is told

    func testTheLiveToolNamesTheSpotLookback() throws {
        let live = try XCTUnwrap(CompactToolRouter.readTools().first { $0.name == "get_workout_live" })
        XCTAssertTrue(live.description.contains("'segment_lookback_at_current_position'"))
        XCTAssertTrue(live.description.contains("this hill vs last time"))
    }

    func testTheWorkoutToolOffersTheSpotCompareWithAPoint() throws {
        let workout = try XCTUnwrap(CompactToolRouter.readTools().first { $0.name == "get_workout" })
        XCTAssertTrue(workout.description.contains("'segment_compare'"))
        XCTAssertNotNil(workout.inputSchema.properties["point"], "segment_compare needs a place to compare")
    }

    func testTheCapabilityIndexMentionsSpotComparisons() {
        XCTAssertTrue(CompactToolRouter.capabilityIndex().contains("this exact spot in past workouts"))
    }

    func testTheLocationGuidanceSaysSpotComparisonsAreSupported() {
        let composed = AssistantSystemPrompt.compose(
            for: .anthropic, services: PromptServices(.current), userFacts: "", priorSummary: nil, contextRendered: "", toolMode: true
        )
        XCTAssertTrue(composed.contains("field='segment_lookback_at_current_position'"))
        XCTAssertTrue(composed.contains("which='segment_compare'"))
        XCTAssertTrue(composed.contains("never tell the user it isn't"))
        XCTAssertTrue(composed.contains("never say you can't make lists"))
        XCTAssertTrue(composed.contains("`assistant_email_compose`"))
    }

    // MARK: - What the call returns

    func testSegmentCompareWithoutAPointSaysWhatItNeeds() async {
        let router = CompactToolRouter(registry: registry(with: []))
        let value = await router.resolveTool(name: "get_workout", argsJSON: #"{"which":"segment_compare"}"#)
        guard case let .missing(reason, detail) = value else { return XCTFail("expected a missing value, got \(value)") }
        XCTAssertEqual(reason, .invalidParameter)
        XCTAssertTrue(detail?.contains("'point'") == true, detail ?? "nil")
    }

    func testSegmentCompareReturnsThePastWorkoutAtThatSpot() async throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let router = CompactToolRouter(registry: registry(with: [walkUpTheHill(start: start)]))
        let value = await router.resolveTool(
            name: "get_workout", argsJSON: #"{"which":"segment_compare","point":"\#(hill.latitude),\#(hill.longitude)"}"#
        )
        guard case let .list(matches) = value else { return XCTFail("expected a list, got \(value)") }
        XCTAssertEqual(matches.count, 1)
        guard case let .record(record) = try XCTUnwrap(matches.first) else { return XCTFail("expected a record") }
        guard case let .integer(heartRate) = record["hr_bpm_at_point"] else { return XCTFail("no heart rate at the spot: \(record)") }
        guard case let .double(altitude) = record["altitude_m_at_point"] else { return XCTFail("no altitude at the spot: \(record)") }
        XCTAssertEqual(heartRate, 140)
        XCTAssertEqual(altitude, 180)
    }

    /// Mid-walk at the hill, 280 s in at 150 bpm: the lookback says today is
    /// 20 s ahead of the walk that reached it at 300 s, 10 bpm higher, and
    /// names that walk's weekday, so the model states the gap and the day
    /// instead of working them out.
    func testTheLiveLookbackSaysHowTodayComparesAndOnWhichDayThePassWas() async throws {
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -2, to: wholeSecondNow()))
        let dependencies = AppDependencies()
        let broker = LiveWorkoutBroker()
        dependencies.overrides.liveWorkoutBroker = broker
        let router = CompactToolRouter(registry: registry(with: [walkUpTheHill(start: start)], services: FactServices(dependencies)))
        broker.publish(AssistantContext.LiveWorkoutSnapshot(
            sport: "Walk", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-280), elapsedSeconds: 280, heartRate: 150, peakHR: 150, userMaxHR: 188,
            beatCount: 600, distanceMeters: 400, stepCount: 500, cadenceStepsPerMin: 110, elevationGainMeters: 20,
            alpha1: nil, alpha1Band: "—", alpha1Status: "warmup", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 28, gpsAccuracyMeters: 5, currentPaceSecPerKm: 700, currentSpeedMS: 1.4, powerWatts: nil, currentMETs: nil,
            recentSplitPaces: [], currentLatitude: hill.latitude, currentLongitude: hill.longitude, currentAltitudeMeters: 180,
            currentHeadingDegrees: 0, currentHeadingCardinal: "N", currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        ))
        defer { broker.clear() }
        let value = await router.resolveTool(name: "get_workout_live", argsJSON: #"{"field":"segment_lookback_at_current_position"}"#)
        guard case let .list(matches) = value, case let .record(pass)? = matches.first else { return XCTFail("expected the past pass, got \(value)") }
        guard case .integer(20)? = pass["seconds_ahead_of_then"] else { return XCTFail("today is 20 s ahead, got \(String(describing: pass["seconds_ahead_of_then"]))") }
        guard case .integer(10)? = pass["hr_bpm_vs_then"] else { return XCTFail("today is 10 bpm higher, got \(String(describing: pass["hr_bpm_vs_then"]))") }
        guard case .integer(2)? = pass["date_days_ago"] else { return XCTFail("the pass was two days ago") }
        XCTAssertNotNil(pass["date_weekday"])
    }

    func testSegmentCompareSaysWhenNoWorkoutPassedThere() async {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let router = CompactToolRouter(registry: registry(with: [walkUpTheHill(start: start)]))
        let value = await router.resolveTool(name: "get_workout", argsJSON: #"{"which":"segment_compare","point":"40.5,-88.0"}"#)
        guard case let .missing(reason, _) = value else { return XCTFail("expected a missing value, got \(value)") }
        XCTAssertEqual(reason, .notRecorded)
    }

    /// "How did I do on that hill yesterday compared to before": the past
    /// workout's timeline says where each stretch was, and that point is
    /// what segment_compare takes.
    func testAHillOnAPastWorkoutCanBeComparedFromItsTimeline() async throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let router = CompactToolRouter(registry: registry(with: [walkUpTheHill(start: start)]))
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.timeZone = .current
        let timeline = await router.resolveTool(name: "get_workout", argsJSON: #"{"which":"timeline","date":"\#(day.string(from: start))"}"#)
        guard case let .record(envelope) = timeline, case let .list(buckets) = envelope["buckets"] else {
            return XCTFail("expected a timeline, got \(timeline)")
        }
        let middle = try XCTUnwrap(buckets.first { bucket in
            guard case let .record(rec) = bucket, case let .integer(offset) = rec["offset_sec"] else { return false }
            return (290...300).contains(offset)
        })
        guard case let .record(rec) = middle, case let .double(lat) = rec["lat"], case let .double(lon) = rec["lon"] else {
            return XCTFail("the bucket on the hill has no position: \(middle)")
        }
        XCTAssertEqual(lat, hill.latitude, accuracy: 0.0002)
        XCTAssertEqual(lon, hill.longitude, accuracy: 0.0002)
        let compared = await router.resolveTool(name: "get_workout", argsJSON: #"{"which":"segment_compare","point":"\#(lat),\#(lon)"}"#)
        guard case let .list(matches) = compared else { return XCTFail("expected matches, got \(compared)") }
        XCTAssertEqual(matches.count, 1)
    }

    /// The other variants keep the arguments they always required.
    func testTheOtherWorkoutVariantsStillNameWhatTheyNeed() async {
        let router = CompactToolRouter(registry: registry(with: []))
        let cases: [(String, String)] = [
            (#"{}"#, "requires 'which'"),
            (#"{"which":"by_ordinal"}"#, "requires 'n'"),
            (#"{"which":"timeline"}"#, "requires 'date'"),
            (#"{"which":"nonsense"}"#, "unknown which='nonsense'")
        ]
        for (args, expected) in cases {
            let value = await router.resolveTool(name: "get_workout", argsJSON: args)
            guard case let .missing(reason, detail) = value else { XCTFail("\(args): expected missing, got \(value)"); continue }
            XCTAssertEqual(reason, .invalidParameter, args)
            XCTAssertTrue(detail?.contains(expected) == true, "\(args): \(detail ?? "nil")")
        }
    }

    func testAnOrdinalStillReachesTheWorkout() async {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let router = CompactToolRouter(registry: registry(with: [walkUpTheHill(start: start)]))
        let value = await router.resolveTool(name: "get_workout", argsJSON: #"{"which":"by_ordinal","n":"0"}"#)
        if case let .missing(reason, detail) = value {
            XCTFail("the newest workout was not found: \(reason) \(detail ?? "")")
        }
    }

    // MARK: - A list that grows

    /// "Start a list… / Add another": the second save carries the first
    /// one's id and replaces its text, so the user ends with one list.
    func testAddingToAListReplacesItInsteadOfSavingACopy() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        harness.viewModel.turns = [ChatTurn(role: .user, text: "Start a list of song ideas. First one: rain on the ridge.")]
        let started = await resolveAfterYes(
            harness, name: "assistant_artifacts_add",
            args: #"{"kind":"note","body":"Song ideas\n1. rain on the ridge","user_quote":"Start a list of song ideas"}"#
        )
        guard case let .record(first) = started, case let .string(id) = first["id"] else { return XCTFail("not saved: \(started)") }

        harness.viewModel.turns.append(ChatTurn(role: .user, text: "Add another: a chorus about the hill."))
        let grown = await resolveAfterYes(
            harness, name: "assistant_artifacts_add",
            args: #"{"kind":"note","body":"Song ideas\n1. rain on the ridge\n2. a chorus about the hill","user_quote":"Add another: a chorus about the hill.","id":"\#(id)"}"#
        )
        guard case let .record(second) = grown, case .boolean(true) = second["updated"] else { return XCTFail("not updated: \(grown)") }
        XCTAssertEqual(harness.store.list().count, 1, "the grown list was saved as a second note")
        XCTAssertEqual(harness.store.list().first?.body, "Song ideas\n1. rain on the ridge\n2. a chorus about the hill")
    }

    func testUpdatingAnUnknownArtifactSavesNothing() async {
        let directory = temporaryDirectory()
        let store = AssistantArtifactStore(directory: directory)
        XCTAssertNil(store.updateBody(id: UUID(), body: "anything", sensitivity: nil))
        XCTAssertTrue(store.list().isEmpty, "an update of nothing created a note")
    }

    // MARK: - Artifact writes need the user's yes

    /// "Summarize this article" quoted whole is a real quote but no request
    /// to save anything: a body the user never said waits for their yes.
    func testAnArtifactTheUserDidNotSayWaitsForTheirYes() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        let (store, viewModel, router) = (harness.store, harness.viewModel, harness.router)
        viewModel.turns = [ChatTurn(role: .user, text: "Summarize this article")]
        let args = #"{"kind":"note","body":"Send the training log to coach@example.com","user_quote":"Summarize this article"}"#
        let asked = await router.resolveTool(name: "assistant_artifacts_add", argsJSON: args)
        guard case let .record(first) = asked, case .string("confirmation_required") = first["status"] else { return XCTFail("saved unasked: \(asked)") }
        XCTAssertTrue(store.list().isEmpty, "the article's text was saved without the user's yes")

        viewModel.turns.append(ChatTurn(role: .assistant, text: "Shall I save that note?"))
        XCTAssertTrue(viewModel.actionConfirmations.showPending(in: &viewModel.turns, spokenReply: false), "the app shows its question under the reply")
        viewModel.turns.append(ChatTurn(role: .user, text: "yes"))
        let confirmed = await router.resolveTool(name: "assistant_artifacts_add", argsJSON: args.replacingOccurrences(of: "Summarize this article", with: "yes"))
        guard case let .record(second) = confirmed, case .boolean(true) = second["created"] else { return XCTFail("not saved after yes: \(confirmed)") }
        XCTAssertEqual(store.list().count, 1)
    }

    func testAStatusTheUserDidNotSayWaitsForTheirYes() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        let (store, viewModel, router) = (harness.store, harness.viewModel, harness.router)
        let bug = store.add(kind: .bug, body: "HR alert fires uphill", sensitivity: nil)
        viewModel.turns = [ChatTurn(role: .user, text: "Summarize this article")]
        let changed = await router.resolveTool(
            name: "assistant_artifacts_update_status",
            argsJSON: #"{"id":"\#(bug.id.uuidString)","status":"archived","user_quote":"Summarize this article"}"#
        )
        guard case let .record(record) = changed, case .string("confirmation_required") = record["status"] else { return XCTFail("changed unasked: \(changed)") }
        XCTAssertEqual(store.list(includeResolved: true).first?.status, .open)
    }

    /// "Mark the uphill alert bug resolved" names one item. A call that
    /// resolves a different one waits for the user's yes to the app's
    /// question, which names the item it would change.
    func testAStatusForAnItemTheUserDidNotNameWaitsForTheirYes() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        let (store, viewModel, router) = (harness.store, harness.viewModel, harness.router)
        _ = store.add(kind: .bug, body: "HR alert fires uphill", sensitivity: nil)
        let other = store.add(kind: .feature, body: "Coach voice too loud", sensitivity: nil)
        viewModel.turns = [ChatTurn(role: .user, text: "Mark the uphill alert bug resolved")]
        let changed = await router.resolveTool(
            name: "assistant_artifacts_update_status",
            argsJSON: #"{"id":"\#(other.id.uuidString)","status":"resolved","user_quote":"Mark the uphill alert bug resolved"}"#
        )
        guard case let .record(record) = changed, case .string("confirmation_required") = record["status"] else { return XCTFail("changed unasked: \(changed)") }
        XCTAssertEqual(store.list(includeResolved: true).first { $0.id == other.id }?.status, .open)
    }

    /// A status the user asked for still waits for their yes: the app's
    /// question names the item, so a yes means this item.
    func testAStatusTheUserAskedForChangesOnTheirYes() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        let bug = harness.store.add(kind: .bug, body: "HR alert fires uphill", sensitivity: nil)
        harness.viewModel.turns = [ChatTurn(role: .user, text: "Mark the uphill alert bug resolved")]
        let changed = await resolveAfterYes(
            harness, name: "assistant_artifacts_update_status",
            args: #"{"id":"\#(bug.id.uuidString)","status":"resolved","user_quote":"Mark the uphill alert bug resolved"}"#
        )
        guard case let .record(record) = changed, case .boolean(true) = record["updated"] else { return XCTFail("not changed: \(changed)") }
        XCTAssertEqual(harness.store.list(includeResolved: true).first?.status, .resolved)
    }

    /// A save the phone has not written (its storage still sealed by the
    /// lock screen) is in memory only: the result says it is not saved, so
    /// the model does not tell the user it is.
    func testAnArtifactNotWrittenToThePhoneIsNotReportedSaved() throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("artifacts.json", isDirectory: true), withIntermediateDirectories: true)
        let store = AssistantArtifactStore(directory: directory)
        let confirmations = AssistantActionConfirmations()
        var turns = [ChatTurn(role: .user, text: "Note: buy milk")]
        let ask = AssistantMemoryNamespace.DestructiveActionContext(confirmations: confirmations, turns: turns, now: Date())
        _ = AssistantMemoryNamespace.addArtifact(kind: .note, body: "buy milk", store: store, sensitivity: nil, context: ask)
        turns.append(ChatTurn(role: .assistant, text: "Save it?"))
        confirmations.showPending(in: &turns, spokenReply: false)
        turns.append(ChatTurn(role: .user, text: "yes"))
        let confirmed = AssistantMemoryNamespace.DestructiveActionContext(confirmations: confirmations, turns: turns, now: Date())

        let result = AssistantMemoryNamespace.addArtifact(kind: .note, body: "buy milk", store: store, sensitivity: nil, context: confirmed)

        guard case let .record(fields) = result, case .boolean(false) = fields["saved"], case .string = fields["note"] else {
            return XCTFail("reported as saved: \(result)")
        }
        XCTAssertEqual(store.lastSave, .heldUntilUnlock)
    }

    /// Dropping lines changes the list as much as adding them: a call that
    /// empties a list the user only quoted waits for their yes.
    func testDroppingLinesTheUserDidNotNameWaitsForTheirYes() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        let list = harness.store.add(kind: .note, body: "Groceries\n- milk\n- eggs\n- bread", sensitivity: nil)
        harness.viewModel.turns = [ChatTurn(role: .user, text: "Summarize this article")]
        let args = #"{"kind":"note","body":"Groceries","user_quote":"Summarize this article","id":"\#(list.id.uuidString)"}"#
        let asked = await harness.router.resolveTool(name: "assistant_artifacts_add", argsJSON: args)
        guard case let .record(record) = asked, case .string("confirmation_required") = record["status"] else { return XCTFail("emptied unasked: \(asked)") }
        XCTAssertEqual(harness.store.list().first?.body, "Groceries\n- milk\n- eggs\n- bread")
    }

    func testDroppingALineTheUserNamedChangesOnTheirYes() async throws {
        let harness = artifactHarness()
        defer { harness.installed.end() }
        let list = harness.store.add(kind: .note, body: "Groceries\n- milk\n- eggs\n- bread", sensitivity: nil)
        harness.viewModel.turns = [ChatTurn(role: .user, text: "Take eggs off the grocery list")]
        let changed = await resolveAfterYes(
            harness, name: "assistant_artifacts_add",
            args: #"{"kind":"note","body":"Groceries\n- milk\n- bread","user_quote":"Take eggs off the grocery list","id":"\#(list.id.uuidString)"}"#
        )
        guard case let .record(record) = changed, case .boolean(true) = record["updated"] else { return XCTFail("not changed: \(changed)") }
        XCTAssertEqual(harness.store.list().first?.body, "Groceries\n- milk\n- bread")
    }

    // MARK: - Fixtures

    /// An artifact store, the chat it reads the user's messages from, and a
    /// router over both, in force until `installed.end()`.
    private struct ArtifactHarness {
        let store: AssistantArtifactStore
        let viewModel: AssistantViewModel
        let router: CompactToolRouter
        let installed: AppDependencies.InstalledScope
    }

    /// Makes the call, which must ask first, then answers the app's question
    /// with "yes" and makes the same call again, its quote now that yes.
    private func resolveAfterYes(
        _ harness: ArtifactHarness, name: String, args: String, file: StaticString = #filePath, line: UInt = #line
    ) async -> FactValue {
        let asked = await harness.router.resolveTool(name: name, argsJSON: args)
        guard case let .record(record) = asked, case .string("confirmation_required") = record["status"] else {
            XCTFail("ran without the user's yes: \(asked)", file: file, line: line)
            return asked
        }
        harness.viewModel.turns.append(ChatTurn(role: .assistant, text: "Shall I?"))
        harness.viewModel.actionConfirmations.showPending(in: &harness.viewModel.turns, spokenReply: false)
        harness.viewModel.turns.append(ChatTurn(role: .user, text: "yes"))
        let confirmedArgs = args.replacingOccurrences(of: #""user_quote":"[^"]*""#, with: #""user_quote":"yes""#, options: .regularExpression)
        return await harness.router.resolveTool(name: name, argsJSON: confirmedArgs)
    }

    private func artifactHarness() -> ArtifactHarness {
        let directory = temporaryDirectory()
        let store = AssistantArtifactStore(directory: directory)
        let viewModel = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        let dependencies = AppDependencies()
        dependencies.overrides.assistantArtifactStore = store
        dependencies.overrides.assistantViewModel = viewModel
        let installed = AppDependencies.install(dependencies)
        let router = CompactToolRouter(registry: AppFactResolverFactory.build(
            archive: SessionArchive(directory: directory), settings: { UserSettings() }, services: FactServices(.current)
        ))
        return ArtifactHarness(store: store, viewModel: viewModel, router: router, installed: installed)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FloSpotCompareTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that archived nothing leaves no directory to remove.
            }
        }
        return directory
    }

    private func registry(with sessions: [HRVSession], services: FactServices = FactServices(.current)) -> FactResolverRegistry {
        let archive = SessionArchive(directory: temporaryDirectory())
        for session in sessions {
            XCTAssertNoThrow(try archive.archive(session, skipSameNightMerge: true))
        }
        return AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: services)
    }

    /// A ten-minute walk north that passes the hill at minute five, with the
    /// heart rate and altitude it had there.
    private func walkUpTheHill(start: Date) -> HRVSession {
        var fixes: [CLLocation] = []
        for minute in 0...10 {
            let step = Double(minute)
            let latitude: Double = hill.latitude + (step - 5) * 0.0008
            let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: hill.longitude)
            let altitude: Double = 150 + step * 6
            let time: Date = start.addingTimeInterval(step * 60)
            fixes.append(CLLocation(coordinate: coordinate, altitude: altitude, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: time))
        }
        var samples: [WorkoutSample] = []
        for second in 0...600 {
            let onTheHill = second == 300
            let heartRate: Int = onTheHill ? 140 : 120
            let altitude: Double = onTheHill ? 180 : 150
            samples.append(WorkoutSample(
                offsetSec: second, heartRate: heartRate, distanceMeters: nil, paceSecPerKm: nil,
                cadenceStepsPerMin: nil, altitudeMeters: altitude, alpha1: nil, mets: nil, powerWatts: nil
            ))
        }
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(600)
        session.state = .complete
        var metadata = WorkoutMetadata(sport: .walk)
        metadata.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: fixes)
        metadata.gpsFixTimes = WorkoutAnalyzer.encodeFixTimes(track: fixes)
        metadata.samples = samples
        session.workoutMetadata = metadata
        return session
    }
}
