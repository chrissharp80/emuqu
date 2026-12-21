@testable import Emuqu
import XCTest

/// Workout numbers, alerts and lists asked for out loud, answered by the app.
@MainActor
final class SpokenRequestTests: XCTestCase {
    // MARK: Workout numbers

    func testTheWorkoutsNumbersAreReadFromTheWorkout() throws {
        let expected = [
            "what's my pace": "Your pace is \(try XCTUnwrap(DeterministicIntent.paceText(324))).",
            "how far have I gone": "You've gone \(UnitsPreferenceStore.current.formatDistance(meters: 4_361)).",
            "how long have I been running": "Your workout time is 24 minutes.",
            "can you tell me my cadence please": "Your cadence is 168.",
            "what's my cadence": "Your cadence is 168.",
            "how much have I climbed": "You've climbed \(UnitsPreferenceStore.current.formatElevation(meters: 36)).",
            "what zone am I in": "You're in zone 4, heart rate 152.",
            "how fast was my last mile": "Your last mile was 8:03."
        ]
        for (question, answer) in expected { XCTAssertEqual(DeterministicIntent.tryMatch(question, in: context()), answer, question) }
    }

    func testTheSplitCalledLastIsTheMostRecentOne() throws {
        var flat = context()
        flat.liveWorkout = snapshot(grade: 0)
        let answer = try XCTUnwrap(DeterministicIntent.tryMatch("why am I so slow", in: flat))
        XCTAssertTrue(answer.contains("your last split was \(try XCTUnwrap(DeterministicIntent.paceText(330)))"), answer)
    }

    func testOtherPaceQuestionsGoToTheModel() {
        let questions = [
            "what was my pace on tuesday", "what pace should I run", "what's a good cadence", "is my pace too fast for zone two", "what was my last mile on my last run",
            "what is zone 2", "can I hold this pace", "how far have I got left", "how far is this run", "what's the elevation here", "how's the climb looking", "how far am I from home",
            "am I on pace", "am I in the right zone", "how long am I going for", "how many miles am I doing today", "what's the pace for today", "is this the last mile", "how many miles did I run today",
            "how far is that", "how's the last mile looking", "what's the total elevation for this run"
        ]
        for question in questions {
            XCTAssertNil(DeterministicIntent.matchedPattern(for: question, live: true), question)
        }
        XCTAssertNil(DeterministicIntent.matchedPattern(for: "what's my pace"), "no workout: the model answers")
    }

    func testAPausedWorkoutHasNoPace() {
        var paused = context()
        paused.liveWorkout?.workoutPaused = true
        XCTAssertNil(DeterministicIntent.tryMatch("what's my pace", in: paused))
    }

    func testTheLastSplitIsTheLastWholeOne() {
        XCTAssertNil(DeterministicIntent.lastSplitSeconds(of: 1_000, in: samples(speed: 2, seconds: 400)), "800 m is no kilometre yet")
        XCTAssertEqual(DeterministicIntent.lastSplitSeconds(of: 1_000, in: samples(speed: 2, seconds: 600)), 500)
        XCTAssertEqual(DeterministicIntent.lastSplitSeconds(of: 1_000, in: samples(speed: 2, seconds: 1_200)), 500)
    }

    // MARK: Alerts

    func testAnAlertIsReadOnlyDuringAWorkoutAndOnlyForWhatIsStillToCome() {
        let live = context().liveWorkout
        let alerts = [
            "tell me if my heart rate goes over 150": "heart rate over 150", "Tell me if I go over 150": "heart rate over 150",
            "tell me when my heart rate drops to 120": "heart rate under 120", "let me know when it gets down to one twenty": "heart rate under 120",
            "warn me when my heart rate gets to 175": "heart rate over 175", "keep it under 150": "heart rate over 150", "keep my heart rate above 120": "heart rate under 120",
            "let me know when I hit five miles": "5 miles", "remind me at 45 minutes": "45 minutes", "tell me every 10 minutes": "every 10 minutes"
        ]
        for (said, alert) in alerts {
            XCTAssertEqual(SpokenRequest.readAloud(said, live: live), .workoutAlert(alert), said)
            let below = WorkoutThreshold.parsePlainText(alert, languageCode: "en")?.condition == .lessThan
            XCTAssertEqual(below, alert.contains("under"), alert)
        }
        let notOurs = [
            "tell me if my heart rate goes over 150 or under 120", "tell me if I go over 10 minutes a mile", "tell me when I get below 8 minute pace", "tell me if I go over 10 miles an hour",
            "tell me when I've been running for half an hour", "tell me when I've run another 5 miles", "let me know when I've climbed 300 meters", "tell me when I get within 1 mile of home",
            "tell me when I hit 2 miles to go", "tell me when I hit 2 miles", "tell me at 20 minutes", "don't tell me when I hit 5 miles", "tell me if my heart rate was over 150 yesterday"
        ]
        for said in notOurs { XCTAssertNil(SpokenRequest.readAloud(said, live: live), said) }
        XCTAssertNil(SpokenRequest.readAloud("tell me when I last ran 5 miles", live: live))
        XCTAssertNil(SpokenRequest.readAloud("tell me if my heart rate goes over 150", live: nil))
    }

    /// The app's question is spoken word for word or not at all, so the
    /// number check must not take the limit in it for a heart-rate claim.
    func testTheAlertQuestionSurvivesTheNumberCheck() {
        let live = context()
        let state = MetricsVerifier.AppState(
            settings: live.userSettings, trainingMetricsCache: AppDependencies().analysis.trainingMetricsCache, archive: live.archive, now: live.now, sharing: .allData, liveWorkout: live.liveWorkout
        )
        for words in ["heart rate over 170", "heart rate under 130", "5 miles"] {
            let question = WorkoutControlNamespace.addAlertQuestion(words)
            XCTAssertEqual(MetricsVerifier.verifyReply(question, after: "", against: state).correctedText ?? question, question)
        }
    }

    // MARK: Lists

    func testAListIsStartedAddedToReadAndTrimmedEachAfterAYes() throws {
        let chat = try makeChat()
        defer { chat.installed.end() }
        XCTAssertEqual(say("add milk and eggs to my grocery list", in: chat), "OK")
        XCTAssertTrue(chat.store.list().isEmpty, "nothing is saved before the yes")
        XCTAssertEqual(chat.viewModel.turns.last?.confirmationPrompt, "Start a new list, “Groceries”, with “milk and eggs”?")
        XCTAssertEqual(sayYes(in: chat), "Done")
        XCTAssertEqual(chat.store.list().first?.body, "Groceries\n- milk and eggs")

        _ = say("put Cheerios on my shopping list", in: chat)
        XCTAssertEqual(sayYes(in: chat), "Done")
        XCTAssertEqual(say("read me my list", in: chat), "Groceries: milk and eggs and Cheerios.")

        _ = say("take the eggs off my grocery list", in: chat)
        XCTAssertEqual(sayYes(in: chat), "Done")
        XCTAssertEqual(chat.store.list().map(\.body), ["Groceries\n- milk\n- Cheerios"])
        XCTAssertEqual(say("take bread off my list", in: chat), "“bread” isn't on your list “Groceries”.")
    }

    func testANoLeavesTheListAsItWas() throws {
        let chat = try makeChat()
        defer { chat.installed.end() }
        _ = say("add milk to my grocery list", in: chat)
        markHeard(in: chat)
        XCTAssertEqual(say("no thanks", in: chat), "OK")
        XCTAssertFalse(chat.viewModel.servedSpokenRequest("yes", fromVoice: true), "a later yes answers nothing")
        XCTAssertTrue(chat.store.list().isEmpty)
    }

    func testAYesToAQuestionThatWasNeverHeardAsksAgain() throws {
        let chat = try makeChat()
        defer { chat.installed.end() }
        _ = say("add milk to my grocery list", in: chat)
        XCTAssertEqual(say("yes", in: chat), "OK")
        XCTAssertNotNil(chat.viewModel.turns.last?.confirmationPrompt)
        XCTAssertTrue(chat.store.list().isEmpty)
    }

    func testAListTheModelSavedIsTheSameList() throws {
        let chat = try makeChat()
        defer { chat.installed.end() }
        chat.store.add(kind: .note, body: "Grocery list:\n• bread\n• coffee", sensitivity: nil)
        chat.store.add(kind: .note, body: "call the dentist", sensitivity: nil)
        XCTAssertEqual(say("what's on my list", in: chat), "Grocery list: bread and coffee.")
    }

    func testListsTheModelsWriteTheirOwnWayAreRead() throws {
        for body in ["Groceries: milk, eggs", "**Grocery list**\n1. milk\n2. eggs", "Grocery list (2 items)\n* milk\n* eggs", "Shopping list\nmilk\neggs"] {
            let list = try XCTUnwrap(SpokenList(AssistantArtifactStore.Artifact(kind: .note, body: body)), body)
            XCTAssertTrue(list.isListNamed("grocery"), body)
            XCTAssertEqual(list.listedLines, ["milk", "eggs"], body)
        }
        for body in ["call the dentist", "Groceries\n- [x] milk\n- [ ] eggs", "Groceries\nProduce:\n- apples\nDairy:\n- milk"] {
            XCTAssertNil(SpokenList(AssistantArtifactStore.Artifact(kind: .note, body: body)), body)
        }
    }

    func testAListWrittenOutInTheChatIsTheModels() throws {
        let chat = try makeChat()
        defer { chat.installed.end() }
        chat.viewModel.turns = [ChatTurn(role: .assistant, text: "Your list so far: milk, eggs.", providerID: .anthropic)]
        XCTAssertNil(say("what's on my list", in: chat))
        XCTAssertEqual(chat.viewModel.turns.count, 1)
    }

    func testTakingSomethingOffLeavesTheRest() {
        XCTAssertEqual(SpokenList.taking("eggs", off: ["milk and eggs", "bread"])?.left, ["milk", "bread"])
        XCTAssertEqual(SpokenList.taking("milk and bread", off: ["milk", "eggs", "bread"])?.left, ["eggs"])
        XCTAssertEqual(SpokenList.taking("eggs", off: ["dozen eggs", "milk"])?.gone, "dozen eggs")
        XCTAssertEqual(SpokenList.taking("mac and cheese", off: ["mac and cheese", "cheese"])?.left, ["cheese"])
        XCTAssertEqual(SpokenList.taking("salt and pepper", off: ["sea salt crackers", "pepper"])?.gone, "sea salt crackers and pepper", "the question names every line that goes")
        XCTAssertNil(SpokenList.taking("milk", off: ["oat milk", "almond milk"]), "which one is the user's to say")
        XCTAssertNil(SpokenList.taking("eggs", off: ["milk and dozen eggs"]))
    }

    func testWhatIsNotTheUsersListGoesToTheModel() {
        let others = [
            "add bob to my contacts list", "add this to my list", "make me a packing list", "make a packing list with what I need for an ultra", "put the same things on my list",
            "remove the last one from my list", "add this run to my route list", "make a workout list", "take a look at my list", "add milk to my wedding guest seating list"
        ]
        for text in others {
            switch SpokenRequest.readAloud(text, live: nil) {
            case nil: break
            case let .listAdd(_, list, mayStart): XCTAssertFalse(mayStart, "\(text) started \(list ?? "a list")")
            case let other: XCTFail("\(text) read as \(String(describing: other))")
            }
        }
    }

    // MARK: A claimed change

    func testAClaimIsReadOnlyInAnswerToARequest() {
        for reply in ["I've added milk to your list.", "Milk has been added.", "Here's your updated shopping list:", "I'll let you know when you hit 150."] {
            XCTAssertTrue(UnmadeChangeClaim.claimsAChange(reply), reply)
        }
        for reply in ["I haven't added it.", "I already added milk earlier.", "I've added up your miles: 12.", "You ran 5 miles.", "Your workout was saved on Tuesday."] {
            XCTAssertFalse(UnmadeChangeClaim.claimsAChange(reply), reply)
        }
        for request in ["add milk to my list", "can you remember my shoe size", "tell me when I get home", "take eggs off my list"] {
            XCTAssertTrue(UnmadeChangeClaim.asksForAChange([ChatTurn(role: .user, text: request)]), request)
        }
        let questions = [
            "did you add milk to my list", "add a rest day on Wednesday to that plan", "put that in a table", "make me a packing list for a marathon", "tell me if my threshold changed",
            "remind me what my max heart rate is", "add up my miles", "make me a training plan", "what did I log", "remember when I ran in Boulder", "tell me about my week"
        ]
        for question in questions {
            XCTAssertFalse(UnmadeChangeClaim.asksForAChange([ChatTurn(role: .user, text: question)]), question)
        }
    }

    func testACorrectionFollowsWhatVoiceAlreadySaid() throws {
        let chat = try makeChat()
        defer { chat.installed.end() }
        let reply = ChatTurn(role: .assistant, text: "")
        chat.viewModel.turns = [ChatTurn(role: .user, text: "add milk to my list"), reply]
        let buffer = StreamTextBuffer(owner: chat.viewModel, turnID: reply.id)
        buffer.append(chunk: "Sure! I've added milk to your list. ", thisRoundIsEmpty: true)
        chat.viewModel.speakableTextCursor[reply.id] = 5
        buffer.replaceUnreleasedText { UnmadeChangeClaim.honestReply(to: $0, awaitingYes: false) }
        XCTAssertEqual(chat.viewModel.turns.last?.text, "Sure! I couldn't do that. Nothing was saved or changed.")
        XCTAssertEqual(UnmadeChangeClaim.honestReply(to: "Your pace is fine. I've added milk.", awaitingYes: true), "Your pace is fine.")
    }

    func testOnlyAToolThatDidItBacksAClaim() {
        XCTAssertTrue(UnmadeChangeClaim.didChange(write: .confirmed, resultJSON: #"{"value":{"created":true}}"#))
        XCTAssertFalse(UnmadeChangeClaim.didChange(write: .confirmed, resultJSON: #"{"value":{"status":"confirmation_required"}}"#))
        XCTAssertFalse(UnmadeChangeClaim.didChange(write: .confirmed, resultJSON: #"{"missingReason":"invalidParameter"}"#))
        XCTAssertFalse(UnmadeChangeClaim.didChange(write: nil, resultJSON: #"{"value":[]}"#), "a read tool declares no write")
        XCTAssertFalse(UnmadeChangeClaim.didChange(write: .readOnly, resultJSON: #"{"value":{"connected":true}}"#))
    }

    // MARK: Fixtures

    private struct Chat {
        let store: AssistantArtifactStore
        let viewModel: AssistantViewModel
        let installed: AppDependencies.InstalledScope
    }

    private func makeChat() throws -> Chat {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SpokenRequestTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let dependencies = AppDependencies()
        let store = AssistantArtifactStore(directory: directory)
        dependencies.overrides.assistantArtifactStore = store
        let viewModel = AssistantViewModel(
            services: ChatServices(dependencies),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        dependencies.overrides.assistantViewModel = viewModel
        viewModel.turns = []
        return Chat(store: store, viewModel: viewModel, installed: AppDependencies.install(dependencies))
    }

    private func say(_ text: String, in chat: Chat) -> String? {
        chat.viewModel.servedSpokenRequest(text, fromVoice: true) ? chat.viewModel.turns.last?.text : nil
    }

    private func markHeard(in chat: Chat) {
        guard let id = chat.viewModel.turns.last?.id else { return XCTFail("no reply") }
        chat.viewModel.actionConfirmations.markSpoken(promptTurnID: id)
    }

    private func sayYes(in chat: Chat) -> String? {
        markHeard(in: chat)
        return say("yes", in: chat)
    }

    private func samples(speed: Double, seconds: Int) -> [WorkoutSample] {
        (0 ... seconds).map { second in
            WorkoutSample(offsetSec: second, heartRate: nil, distanceMeters: Double(second) * speed, paceSecPerKm: nil, cadenceStepsPerMin: nil, altitudeMeters: nil, alpha1: nil, mets: nil, powerWatts: nil)
        }
    }

    private func snapshot(grade: Double? = nil) -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-1_450), elapsedSeconds: 1_450, heartRate: 152, peakHR: 161, userMaxHR: 180,
            beatCount: 3_500, distanceMeters: 4_361, stepCount: 3_990, cadenceStepsPerMin: 168, elevationGainMeters: 36,
            alpha1: nil, alpha1Band: "Unknown", alpha1Status: "ok", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 1_400, gpsAccuracyMeters: 5, currentPaceSecPerKm: 324, currentSpeedMS: 3.086, powerWatts: nil, currentMETs: nil,
            recentSplitPaces: [330, 335], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: grade, unitsPreference: "metric", targetZone: nil
        )
    }

    private func context() -> DeterministicIntent.MatchContext {
        DeterministicIntent.MatchContext(
            now: Date(), archive: SessionArchive(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            userSettings: UserSettings(), liveWorkout: snapshot(), liveSamples: samples(speed: 10.0 / 3, seconds: 1_200)
        )
    }
}
