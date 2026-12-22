@testable import Emuqu
import XCTest

/// A reply's numbers are checked against last night's sleep, today's
/// overnight and today's training load when the user's turn asks about now,
/// and on a turn about another time only where the reply itself places them
/// at now. A reply to "How did I sleep on Monday?" that says "you slept 5
/// hours" without naming Monday is about Monday: correcting it to last
/// night's value would show, speak and save a false number.
@MainActor
final class TurnReferentVerificationTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        MetricsVerifier.clearCorrections()
    }

    override func tearDown() async throws {
        MetricsVerifier.clearCorrections()
        try await super.tearDown()
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TurnReferentVerificationTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that wrote nothing leaves no directory to remove.
            }
        }
        return directory
    }

    // MARK: - Which time the turn asks about

    func testAQuestionAboutAnotherNightIsNotAboutNow() {
        let another = [
            "How did I sleep on Monday?", "How did I sleep the night before last night?",
            "What was my sleep efficiency on Nov 25?", "What's my average sleep this month?",
            "How did I sleep yesterday?", "How did I sleep 3 nights ago?"
        ]
        for question in another {
            XCTAssertTrue(MetricsVerifier.turnAsksAboutAnotherTime([question]), question)
        }
        let now = [
            "How did I sleep?", "How did I sleep last night?",
            "How was my sleep last night compared to Monday?", "What's my TSB today?", ""
        ]
        for question in now {
            XCTAssertFalse(MetricsVerifier.turnAsksAboutAnotherTime([question]), question)
        }
    }

    /// A follow-up that names no time leans on the question before it; one
    /// that names a time decides for itself.
    func testAFollowUpReadsThePreviousQuestion() {
        XCTAssertTrue(MetricsVerifier.turnAsksAboutAnotherTime(["And the efficiency?", "How did I sleep on Monday?"]))
        XCTAssertFalse(MetricsVerifier.turnAsksAboutAnotherTime(["And last night?", "How did I sleep on Monday?"]))
        XCTAssertTrue(MetricsVerifier.turnAsksAboutAnotherTime(["And on Monday?", "How did I sleep last night?"]))
    }

    /// The user asks in any of the app's languages: a weekday, a month or a
    /// past day in each is another time, and last night or today is now.
    func testAQuestionInEveryAppLanguageNamesItsTime() {
        let another = [
            "Wie habe ich am Montag geschlafen?", "Wie habe ich im März geschlafen?", "Wie habe ich gestern geschlafen?",
            "Comment ai-je dormi lundi ?", "¿Cómo dormí el martes?", "Como dormi na segunda-feira?", "Come ho dormito mercoledì?",
            "Hoe sliep ik op dinsdag?", "Hvordan sov jeg i torsdags?", "Hvordan sov jeg på fredag?", "Hur sov jag i måndags?",
            "Miten nukuin tiistaina?", "Hvernig svaf ég á mánudaginn?", "Как я спал в среду?", "Как я спал вчера?",
            "月曜日はよく眠れましたか？", "我星期一睡得怎么样？", "월요일에 잠은 어땠어?", "كيف نمت يوم الاثنين؟"
        ]
        for question in another {
            XCTAssertEqual(MetricsVerifier.namedTime(in: question), .another, question)
        }
        let now = [
            "Wie habe ich letzte Nacht geschlafen?", "¿Cómo dormí anoche?", "Как я спал прошлой ночью?", "Comment ai-je dormi cette nuit ?",
            "昨夜はよく眠れましたか？", "我昨晚睡得怎么样？", "어젯밤 잠은 어땠어?"
        ]
        for question in now {
            XCTAssertEqual(MetricsVerifier.namedTime(in: question), .now, question)
        }
    }

    /// The usual ways to say last night and this morning in each app
    /// language are now, not another time.
    func testLastNightInEveryAppLanguageIsNow() {
        let lastNight = [
            "Comment ai-je dormi hier soir ?", "Wie habe ich gestern Abend geschlafen?", "Wie habe ich gestern Nacht geschlafen?",
            "Hur sov jag i går kväll?", "Hvordan sov jeg i går kveld?", "Hvordan sov jeg i aftes?", "Как я спал вчера вечером?",
            "Miten nukuin eilen illalla?", "Hvernig svaf ég í gærkvöldi?", "Como dormi ontem à noite?", "Come ho dormito ieri sera?",
            "Hoe sliep ik gisteravond?", "¿Cómo dormí la noche pasada?", "كيف نمت ليلة أمس؟", "ゆうべはよく眠れた？",
            "昨天晚上睡得好吗？", "간밤에 잘 잤어?", "Wie fühle ich mich heute Morgen?", "Comment je me sens ce matin ?",
            "Hur mår jag i morse?", "Как я сегодня утром?", "كيف حالي صباح اليوم؟"
        ]
        for question in lastNight {
            XCTAssertEqual(MetricsVerifier.namedTime(in: question), .now, question)
        }
    }

    /// A word that also means something else is not read as now: Arabic
    /// "اليوم" in "per day" is not today.
    func testAWordThatAlsoMeansSomethingElseIsNotNow() {
        XCTAssertNotEqual(MetricsVerifier.namedTime(in: "كم ساعة أنام في اليوم في المتوسط؟"), .now, "a per-day average is not today")
    }

    /// A word that names another time in one language is read as one in
    /// every question, though it means something else elsewhere: a false
    /// "another time" skips the checks, a missed one rewrites a number.
    func testAnAmbiguousPastWordStillNamesAnotherTime() {
        for question in [
            "Quelle était ma charge d'entraînement hier ?", "Qual è la mia HRV media?", "Как я спал в прошлую среду?",
            "Что было с пульсом в прошлую пятницу?"
        ] {
            XCTAssertEqual(MetricsVerifier.namedTime(in: question), .another, question)
        }
        XCTAssertEqual(MetricsVerifier.namedTime(in: "Comment ai-je dormi hier soir ?"), .now)
    }

    /// The weekday and month names are read for exactly the app's languages.
    func testTheTimeWordsCoverTheAppsLanguages() {
        let shipped = AppLanguage.allCases.filter { $0 != .system }.map(\.rawValue)
        XCTAssertEqual(Set(MetricsVerifier.TurnWords.appLanguages), Set(shipped))
    }

    /// A range of hours and a score out of five are not dates; a date with a
    /// year, or after "on", is.
    func testARangeOrAScoreIsNotADate() {
        for question in ["Did I get my 7-9 hours?", "Is 4/5 a good feeling score?", "Was 7.5 hours enough?"] {
            XCTAssertNil(MetricsVerifier.namedTime(in: question), question)
        }
        for question in ["How did I sleep on 11/30?", "How did I sleep on 2026-11-25?", "Wie habe ich am 24.11.2026 geschlafen?"] {
            XCTAssertEqual(MetricsVerifier.namedTime(in: question), .another, question)
        }
    }

    /// Only a follow-up leans on the question before it: a new question that
    /// names no time is about now.
    func testOnlyAFollowUpLeansOnTheQuestionBeforeIt() {
        XCTAssertFalse(MetricsVerifier.turnAsksAboutAnotherTime(["What's my TSB?", "How did I sleep on Monday?"]))
        XCTAssertTrue(MetricsVerifier.turnAsksAboutAnotherTime(["What about the efficiency?", "How did I sleep on Monday?"]))
        XCTAssertTrue(MetricsVerifier.turnAsksAboutAnotherTime(["Und die Effizienz?", "Wie habe ich am Montag geschlafen?"]))
        XCTAssertTrue(MetricsVerifier.turnAsksAboutAnotherTime(["¿Y la eficiencia?", "¿Cómo dormí el martes?"]))
    }

    func testTheQuestionsAreTheUsersMessagesBeforeTheReply() {
        let turns = [
            ChatTurn(role: .user, text: "Hi"),
            ChatTurn(role: .user, text: "How did I sleep on Monday?"),
            ChatTurn(role: .assistant, text: "Well."),
            ChatTurn(role: .user, text: "And the efficiency?"),
            ChatTurn(role: .assistant, text: "")
        ]
        XCTAssertEqual(MetricsVerifier.questions(answeredBy: 4, in: turns), ["And the efficiency?", "How did I sleep on Monday?"])
        XCTAssertEqual(MetricsVerifier.questions(answeredBy: 9, in: turns), [])
    }

    // MARK: - The check itself

    private func analysis(at date: Date) -> HRVAnalysisResult {
        let timeDomain = TimeDomainMetrics(meanRR: 1000, sdnn: 55, rmssd: 45, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: 12)
        let nonlinear = NonlinearMetrics(sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: 0.8, dfaAlpha1R2: 0.95)
        var result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 400, timeDomain: timeDomain,
            frequencyDomain: FrequencyDomainMetrics(vlf: 300, lf: 900, hf: 700, lfHfRatio: 1.3, totalPower: 1900),
            nonlinear: nonlinear, ansMetrics: nil, artifactPercentage: 1, cleanBeatCount: 400, analysisDate: date
        )
        result.overnightMinHR = 46
        return result
    }

    /// The app's values with one archived night of 6 h 55 min of sleep, the
    /// night `get_sleep` "latest" answers about.
    private func stateWithLastNight() throws -> MetricsVerifier.AppState {
        let archive = SessionArchive(directory: temporaryDirectory())
        let start = Date().addingTimeInterval(-30 * 3600)
        var night = HRVSession(startDate: start, tags: [], sessionType: .overnight)
        night.endDate = start.addingTimeInterval(8 * 3600)
        night.state = .complete
        night.hrvDataQuality = .good
        night.recoveryScore = 7
        night.analysisResult = analysis(at: start)
        night.sleepSnapshot = SleepData(
            date: start, sleepStart: start, sleepEnd: start.addingTimeInterval(415 * 60),
            totalSleepMinutes: 415, inBedMinutes: 437, awakeMinutes: 22, sleepEfficiency: 95, boundarySource: .healthKit
        )
        _ = try archive.archive(night, skipSameNightMerge: true)
        let base = ChatServices(.current).verifiedAppState(sharing: .allData)
        return MetricsVerifier.AppState(settings: base.settings, trainingMetricsCache: base.trainingMetricsCache, archive: archive, now: base.now, sharing: .allData)
    }

    private func verified(_ reply: String, answering questions: [String], in state: MetricsVerifier.AppState) -> String {
        var asked = state
        asked.questions = questions
        return MetricsVerifier.verifyReply(reply, against: asked).correctedText ?? reply
    }

    func testAReplyToAnotherNightIsNotCorrectedToLastNight() throws {
        let state = try stateWithLastNight()
        let reply = "You slept 5 hours and 10 minutes."
        XCTAssertEqual(verified(reply, answering: ["How did I sleep last night?"], in: state), "You slept 6 hours and 55 minutes.")
        XCTAssertEqual(verified(reply, answering: ["How did I sleep?"], in: state), "You slept 6 hours and 55 minutes.")
        XCTAssertEqual(verified(reply, answering: ["How did I sleep on Monday?"], in: state), reply)
        XCTAssertEqual(verified(reply, answering: ["And the efficiency?", "How did I sleep on Monday?"], in: state), reply)
    }

    /// A turn about another time does not switch the checks off for the
    /// whole reply: a claim the reply places at now is still checked.
    func testAClaimPlacedAtNowIsCheckedOnATurnAboutAnotherTime() throws {
        let state = try stateWithLastNight()
        let monday = ["How did I sleep on Monday?"]
        XCTAssertEqual(
            verified("On Monday you slept 7 hours. Last night you slept 5 hours and 10 minutes.", answering: monday, in: state),
            "On Monday you slept 7 hours. Last night you slept 6 hours and 55 minutes."
        )
        XCTAssertEqual(
            verified("## Last night\n- You slept 5 hours and 10 minutes", answering: monday, in: state),
            "## Last night\n- You slept 6 hours and 55 minutes"
        )
    }

    /// A reading taken right now is not last night's: on a turn about
    /// another time it is not checked against the overnight value either.
    func testARightNowReadingIsNotPlacedAtLastNight() throws {
        let state = try stateWithLastNight()
        let reply = "Your RMSSD right now is 31 ms."
        XCTAssertEqual(verified(reply, answering: ["How was my HRV on Monday?"], in: state), reply)
        XCTAssertEqual(verified(reply, answering: ["How is my HRV?"], in: state), reply)
    }

    /// The chat reads the question from the conversation the reply is in.
    func testTheChatChecksAReplyAgainstTheQuestionItAnswers() throws {
        let state = try stateWithLastNight()
        let reply = "You slept 5 hours and 10 minutes."
        XCTAssertEqual(streamed(reply, answering: "How did I sleep on Monday?", against: state), reply)
        XCTAssertEqual(streamed(reply, answering: "How did I sleep last night?", against: state), "You slept 6 hours and 55 minutes.")
    }

    private func streamed(_ reply: String, answering question: String, against state: MetricsVerifier.AppState) -> String {
        let directory = temporaryDirectory()
        let model = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: directory.appendingPathComponent("chat.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("facts.json"))
        )
        let turn = ChatTurn(role: .assistant, text: "")
        model.turns = [ChatTurn(role: .user, text: question), turn]
        let buffer = StreamTextBuffer(owner: model, turnID: turn.id) { state }
        buffer.append(chunk: reply, thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        buffer.releaseHeldText()
        return model.turns.last?.text ?? ""
    }
}
