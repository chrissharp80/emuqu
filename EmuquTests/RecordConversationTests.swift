@testable import Emuqu
import XCTest

/// What the app's own replies may and may not touch.
@MainActor
final class RecordConversationTests: XCTestCase {
    func testAReplysSuggestionsAreSavedAndOldTranscriptsStillLoad() throws {
        var turn = ChatTurn(role: .assistant, text: "Your HRV (RMSSD) was 52.8 ms last night.")
        let old = try JSONEncoder().encode(turn)
        XCTAssertNil(try JSONDecoder().decode(ChatTurn.self, from: old).suggestions)
        turn.suggestions = [ReplySuggestion(label: "Past 7 days", message: "My average HRV over the past 7 days")]
        XCTAssertEqual(try JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(turn)), turn)
    }

    /// Only Apple's provider asks the dispatcher for a record reply, and only
    /// an Apple turn gives the dispatcher a registry to answer from.
    func testWithNoAppleTurnThereIsNoRecordReply() async {
        let dispatcher = AppleToolDispatcher.shared
        dispatcher.setRegistry(nil)
        let reply = await dispatcher.recordReply(to: "what was my hrv last night", in: [])
        XCTAssertNil(reply)
        XCTAssertFalse(dispatcher.isAnswerFromRecords("Your HRV (RMSSD) was 52.8 ms last night."))
    }

    /// A user who runs on a treadmill and takes quick readings by day.
    private func records(_ sessions: [HRVSession], now: Date) async throws -> RecordAnswerer {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecordConversationTests-\(UUID().uuidString)", isDirectory: true)
        let archive = SessionArchive(directory: directory)
        for session in sessions { _ = try archive.archive(session, skipSameNightMerge: true) }
        let dependencies = AppDependencies()
        dependencies.overrides.sessionArchive = archive
        dependencies.overrides.settingsManager = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        dependencies.overrides.clock = { now }
        let scope = AppDependencies.install(dependencies)
        addTeardownBlock { @MainActor in
            scope.end()
            attempt("RecordConversationTests.cleanUp") { try FileManager.default.removeItem(at: directory) }
        }
        let registry = AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(dependencies))
        return RecordAnswerer(registry: registry, units: await .current(from: registry), context: nil)
    }

    private func session(_ type: SessionType, at start: Date, hours: Double, rmssd: Double = 45, sport: Sport? = nil) -> HRVSession {
        var session = HRVSession(startDate: start, tags: [], sessionType: type)
        session.endDate = start.addingTimeInterval(hours * 3_600)
        session.state = .complete
        session.hrvDataQuality = .good
        session.analysisResult = FloEvalSeeder.analysis(rmssd: rmssd, sdnn: 60, meanHR: 55, at: start)
        session.workoutMetadata = sport.map { WorkoutMetadata(sport: $0) }
        return session
    }

    /// The stored score is 0–10; the reply says the 0–100 one the Dashboard shows.
    func testTrainingAdviceSaysTheScoreTheDashboardShows() async throws {
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3_600)
        let snapshot = AssistantContext.SessionSnapshot(
            id: UUID(), startDate: now.addingTimeInterval(-10 * 3_600), endDate: now.addingTimeInterval(-2 * 3_600), sessionType: SessionType.overnight.rawValue,
            recoveryScore: 9.4, scoreTier: 1, scoreFactors: [], scorePenalties: [], scoreMessage: "Go hard.", timeDomain: nil, frequencyDomain: nil, nonlinear: nil,
            ansMetrics: nil, overnightHR: nil, sleep: nil, vitals: nil, training: nil, tags: [], notes: nil, morningFeeling: nil, morningFeelingTags: [],
            hrvDataQuality: nil, perceivedReadiness: nil, artifactPercentage: nil
        )
        let context = AssistantContext(
            generatedAt: now,
            userProfile: AssistantContext.UserProfileSnapshot(
                age: 44, biologicalSex: "Male",
                fitnessLevel: "intermediate", vo2Max: 48.5, typicalSleepHours: 7.5, customTagNames: ["late caffeine", "travel"],
                maxHR: 178, maxHRIsUserOverride: true, unitsPreference: "imperial",
                onTrainingBreak: false, trainingBreakReason: nil, sleepIntegrationEnabled: true,
                trainingLoadIntegrationEnabled: true, comebackModeActive: false, comebackModeDayInWindow: nil,
                scoreAlgorithmVersion: "v3", scoreHistoryRecomputed: true
            ),
            today: snapshot,
            yesterday: nil,
            yesterdayDiagnostic: nil,
            recent: [],
            baselines: nil,
            trends7Day: nil,
            trends30Day: nil,
            analysisSummary: nil,
            recentWorkouts: []
        )
        let insights = RecordInsights(records: try await records([], now: now), context: context)
        let advice = await insights.answer(RecordQuestion(measure: .advice, work: .one), days: [])
        XCTAssertEqual(advice, "Your recovery score is 94. Go hard.")
    }

    /// "7 h 18 min" is how long, not a day, so it opens no session.
    func testALengthOfTimeIsNotLinkedToASession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecordConversationTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { attempt("RecordConversationTests.cleanUp") { try FileManager.default.removeItem(at: directory) } }
        let archive = SessionArchive(directory: directory)
        _ = try archive.archive(session(.quick, at: Date(), hours: 0.05), skipSameNightMerge: true)
        let sleep = "Sleep was 7 h 18 min, above your usual 6 h 46 min to 7 h 8 min."
        XCTAssertEqual(AssistantCitationResolver.annotate(sleep, archive: archive), sleep)
        XCTAssertTrue(AssistantCitationResolver.annotate("Your HRV today was 45 ms.", archive: archive).contains("[today]("))
    }

    func testEveryKindOfRunIsARunAndADaytimeReadingIsNotANight() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let now = midnight.addingTimeInterval(20 * 3_600)
        let records = try await records([
            session(.overnight, at: midnight.addingTimeInterval(-26 * 3_600), hours: 8, rmssd: 41),
            session(.quick, at: midnight.addingTimeInterval(15 * 3_600), hours: 0.05, rmssd: 80),
            session(.workout, at: midnight.addingTimeInterval(9 * 3_600), hours: 1, sport: .treadmill),
            session(.workout, at: midnight.addingTimeInterval(11 * 3_600), hours: 1, sport: .trailRun),
            session(.workout, at: midnight.addingTimeInterval(13 * 3_600), hours: 1, sport: .indoorBike)
        ], now: now)
        let today = RecordDays(first: records.today, last: records.today)
        let runs = await records.answer(RecordQuestion(measure: .workoutSummary, work: .count, activity: .run), days: [today])
        XCTAssertTrue(runs?.contains("2 runs") ?? false, runs ?? "nil")
        let rides = await records.answer(RecordQuestion(measure: .workoutSummary, work: .count, activity: .ride), days: [today])
        XCTAssertTrue(rides?.contains("1 ride") ?? false, rides ?? "nil")
        let lastNight = await records.answer(RecordQuestion(measure: .rmssd, work: .one), days: [today])
        XCTAssertTrue(lastNight?.hasPrefix("There's no record") ?? false, lastNight ?? "nil")
        let latest = await records.answer(RecordQuestion(measure: .rmssd, work: .one), days: [])
        XCTAssertTrue(latest?.contains("41 ms") ?? false, latest ?? "nil")
        let streak = await records.answer(RecordQuestion(measure: .streak, work: .one), days: [])
        XCTAssertTrue(streak?.contains("1 day in a row") ?? false, streak ?? "nil")
    }

    func testTheLongestNapOfAllSaysWhenItWas() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let records = try await records([
            session(.nap, at: midnight.addingTimeInterval(-200 * 86_400 + 14 * 3_600), hours: 1.25), session(.nap, at: midnight.addingTimeInterval(-10 * 3_600), hours: 0.5)
        ], now: midnight.addingTimeInterval(20 * 3_600))
        let sorter = QuestionSubjectModel()
        await sorter.prepare()
        let conversation = RecordConversation(sorter: sorter)
        let message = "whats the longest nap ive taken"
        let reply = await conversation.reply(to: message, in: [ChatTurn(role: .user, text: message)], records: records)
        XCTAssertTrue(reply?.text.contains("The longest was 1 h 15 min, on ") ?? false, reply?.text ?? "nil")
        XCTAssertTrue(reply?.text.contains("in all your records") ?? false, reply?.text ?? "nil")
    }

    /// "And yesterday?" follows the app's last answer only while that is what the chat is about.
    func testAFollowUpEndsWithANewChatOrAnotherModelsAnswer() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let records = try await records([
            session(.overnight, at: midnight.addingTimeInterval(-2 * 3_600), hours: 8, rmssd: 52), session(.overnight, at: midnight.addingTimeInterval(-26 * 3_600), hours: 8, rmssd: 41)
        ], now: midnight.addingTimeInterval(20 * 3_600))
        let first = ChatTurn(role: .user, text: "what was my hrv last night"), next = ChatTurn(role: .user, text: "and yesterday?")
        let sorter = QuestionSubjectModel()
        await sorter.prepare()
        func followUp(after turns: [ChatTurn]) async -> String? {
            let conversation = RecordConversation(sorter: sorter)
            _ = await conversation.reply(to: first.text, in: [first], records: records)
            return await conversation.reply(to: next.text, in: turns + [next], records: records)?.text
        }
        let same = await followUp(after: [first, ChatTurn(role: .assistant, text: "52 ms", providerID: .apple)])
        XCTAssertTrue(same?.hasPrefix("Your HRV (RMSSD) was 41 ms") ?? false, same ?? "nil")
        let newChat = await followUp(after: [])
        XCTAssertNotEqual(newChat, same)
        let switched = await followUp(after: [first, ChatTurn(role: .assistant, text: "52 ms", providerID: .apple), ChatTurn(role: .user, text: "how long was my run"), ChatTurn(role: .assistant, text: "5 km", providerID: .grok)])
        XCTAssertNotEqual(switched, same)
    }

    /// During a workout the app answers what can't mean the workout under
    /// way, and leaves the workout's own questions to the model, which has
    /// the live numbers.
    func testDuringAWorkoutOnlyQuestionsAboutOtherDaysAreAnswered() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let records = try await records([session(.overnight, at: midnight.addingTimeInterval(-2 * 3_600), hours: 8, rmssd: 52)], now: midnight.addingTimeInterval(9 * 3_600))
        let sorter = QuestionSubjectModel()
        await sorter.prepare()
        func reply(_ message: String) async -> String? {
            await RecordConversation(sorter: sorter).reply(to: message, in: [ChatTurn(role: .user, text: message)], records: records, duringWorkout: true)?.text
        }
        let night = await reply("what was my hrv last night")
        XCTAssertTrue(night?.contains("52 ms") ?? false, night ?? "nil")
        for message in ["what's my pace", "what's my heart rate right now", "what's my hrv right now"] {
            let live = await reply(message)
            XCTAssertNil(live, message)
        }
    }

    func testOnlyTheWorkoutsOwnMeasuresCanMeanTheWorkoutUnderWay() {
        for measure in [RecordQuestion.Measure.pace, .distance, .duration, .workoutHR, .heartRateNow, .signal, .lowestHR, .overview, .advice] {
            XCTAssertTrue(measure.mayMeanThisWorkout, measure.rawValue)
        }
        for measure in [RecordQuestion.Measure.recovery, .rmssd, .sleepTime, .restingHR, .deep, .why, .vo2max] {
            XCTAssertFalse(measure.mayMeanThisWorkout, measure.rawValue)
        }
    }

    /// "The night before" counts back from the night last asked about, and asking again doesn't count back twice.
    func testTheNightBeforeCountsBackFromTheLastAnswer() async throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        let nights = (0 ..< 4).map { (back: Int) -> HRVSession in
            let hours = Double(-2 - 24 * back)
            return session(.overnight, at: midnight.addingTimeInterval(hours * 3_600), hours: 8, rmssd: Double(50 - back))
        }
        let records = try await records(nights, now: midnight.addingTimeInterval(20 * 3_600))
        let sorter = QuestionSubjectModel()
        await sorter.prepare()
        let conversation = RecordConversation(sorter: sorter)
        var turns: [ChatTurn] = []
        for (message, want) in [("what was my hrv last night", "50 ms"), ("and the night before?", "49 ms"), ("and the night before?", "48 ms"), ("and the day before?", "47 ms")] {
            turns.append(ChatTurn(role: .user, text: message))
            for _ in 0 ..< 2 {
                let reply = await conversation.reply(to: message, in: turns, records: records)
                XCTAssertTrue(reply?.text.contains(want) ?? false, "\(message): \(reply?.text ?? "nil")")
            }
            turns.append(ChatTurn(role: .assistant, text: want, providerID: .apple))
        }
    }

    func testABedtimeAfterMidnightIsAClockTime() {
        // 11 PM for someone whose usual bedtime is 12:30 AM.
        XCTAssertEqual(RecordAnswerer.clock(AnalyzeDataClock.analyzeClockAroundMiddle([750, 780, 750, 660])[3]), "11:00 PM")
    }
}
