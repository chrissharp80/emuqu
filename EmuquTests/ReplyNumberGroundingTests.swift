@testable import Emuqu
import XCTest

/// Every number a reply states must come from the data the model was given
/// that turn. A number that doesn't is sent back once, then cut.
@MainActor
final class ReplyNumberGroundingTests: XCTestCase {
    private let lastNight = #"{"value":{"score":22,"previous_score":40,"rmssd_ms":32.04,"overnight_mean_hr_bpm":67.2,"overnight_nadir_hr_bpm":53,"total_sleep_minutes":252,"efficiency_percent":92.1}}"#

    /// `sources` as tool results: JSON read by field, anything else as text.
    private func ungrounded(_ reply: String, _ sources: [String]) -> [String] {
        ReplyNumberGrounding.ungrounded(in: reply, sources: GroundingSources(toolResults: sources)).map(\.text)
    }

    /// The reply from a real conversation, every number in it from the night's record.
    func testAReplyBuiltFromTheDataPasses() {
        let reply = "Recovery 22/100 last night, down from 40 the night before. HRV RMSSD was 32.0 ms with mean overnight heart rate 67 bpm (nadir 53 bpm), while sleep was 4h12m at 92% efficiency."
        XCTAssertEqual(ungrounded(reply, [lastNight]), [])
    }

    func testAnInventedNumberIsCaught() {
        XCTAssertEqual(ungrounded("Your nadir was 49 bpm and your RMSSD 32.0 ms.", [lastNight]), ["49"])
        XCTAssertEqual(ungrounded("You slept 5h40m.", [lastNight]), ["5h40m"])
    }

    /// Unit changes into the unit written, rounding, and differences of grounded numbers.
    func testConversionsAndDifferencesPass() {
        let week = #"{"value":[{"overnight_nadir_hr_bpm":47,"distance_m":6373},{"overnight_nadir_hr_bpm":55}]}"#
        let reply = "Your walk was 3.96 mi. Your nadir was lowest at 47 bpm and highest at 55 bpm, a spread of 8 bpm, about 17% above the low."
        XCTAssertEqual(ungrounded(reply, [week]), [])
    }

    /// A conversion applies only into the unit the reply wrote: 3600 seconds
    /// is 60 minutes, not 60 ms of RMSSD.
    func testAConversionDoesNotGroundAnotherUnit() {
        let night = #"{"value":{"duration_sec":3600}}"#
        XCTAssertEqual(ungrounded("You recorded for 60 minutes.", [night]), [])
        XCTAssertEqual(ungrounded("Your RMSSD was 60 ms.", [night]), ["60"])
    }

    /// A unit ties a number to the kind of value it reads: a heart rate of
    /// 53 bpm grounds "53 bpm" and a bare "53", never "53 ms" of RMSSD.
    func testAUnitTiesANumberToItsKind() {
        let night = #"{"value":{"overnight_nadir_hr_bpm":53}}"#
        XCTAssertEqual(ungrounded("Your RMSSD was 53 ms.", [night]), ["53"])
        XCTAssertEqual(ungrounded("Your nadir was 53 bpm.", [night]), [])
        XCTAssertEqual(ungrounded("It was 53.", [night]), [])
        XCTAssertEqual(ungrounded("Your RMSSD was 53 ms.", ["Lowest heart rate 53 bpm"]), ["53"], "a text source's unit counts too")
        XCTAssertEqual(ungrounded("Your RMSSD was 53 ms.", [#"{"value":{"latest":53}}"#]), [], "a value whose field names no unit may be any kind")
    }

    /// `analyze_data`'s statistics take the kind of the metric beside them.
    func testAStatisticTakesItsMetricsKind() {
        let mean = #"{"value":{"metric":"rmssd_ms","op":"mean","mean":45.2}}"#
        XCTAssertEqual(ungrounded("Your RMSSD averaged 45.2 ms.", [mean]), [])
        XCTAssertEqual(ungrounded("Your heart rate averaged 45.2 bpm.", [mean]), ["45.2"])
    }

    /// A difference or percent change counts only between two numbers the
    /// same sentence states, in one unit: values a reply spreads across
    /// sentences, or of two kinds, license no arithmetic.
    func testADifferenceNeedsBothValuesInTheSentence() {
        let week = #"{"value":[{"overnight_nadir_hr_bpm":47},{"overnight_nadir_hr_bpm":55}]}"#
        XCTAssertEqual(ungrounded("Lowest 47 bpm, highest 55 bpm, 8 bpm apart.", [week]), [])
        XCTAssertEqual(ungrounded("Lowest 47 bpm, highest 55 bpm. That is 8 bpm apart.", [week]), ["8"])
        let mixed = #"{"value":{"rmssd_ms":48,"overnight_nadir_hr_bpm":41}}"#
        XCTAssertEqual(ungrounded("RMSSD 48 ms and nadir 41 bpm, 17% higher.", [mixed]), ["17"])
        let twoNights = #"{"value":[{"rmssd_ms":48},{"rmssd_ms":41}]}"#
        XCTAssertEqual(ungrounded("RMSSD 48 ms against 41 ms, 17% higher.", [twoNights]), [])
        XCTAssertEqual(ungrounded("RMSSD 48 ms, 17% higher.", [twoNights]), ["17"])
    }

    /// The user's own messages ground what they state; Flo's earlier replies
    /// are no source at all.
    func testTheUsersMessagesGround() {
        let stated = GroundingSources(userStated: ["my resting HR was 48 at the doctor"])
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: "A resting rate of 48 bpm is a good sign.", sources: stated).map(\.text), [])
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: "A resting rate of 48 bpm is a good sign.", sources: .none).map(\.text), ["48"])
    }

    /// The data block Apple is given in its prompt grounds its reply; the
    /// prompt's instruction text before it does not.
    func testThePromptsDataSectionGroundsAndItsRulesDoNot() throws {
        let prompt = "Example: RMSSD 72 ms." + AssistantSystemPrompt.Composed.cacheSplitMarker + AssistantSystemPrompt.currentDataHeader + "RMSSD baseline: 48.0ms"
        let data = try XCTUnwrap(AssistantSystemPrompt.currentDataSection(of: prompt))
        let sources = GroundingSources(appData: [data])
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: "Your baseline is 48 ms.", sources: sources).map(\.text), [])
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: "Your RMSSD was 72 ms.", sources: sources).map(\.text), ["72"])
        XCTAssertNil(AssistantSystemPrompt.currentDataSection(of: "Example: RMSSD 72 ms."))
    }

    /// The app's change lines ground a change said as its size.
    func testAChangeLineGroundsItsSize() {
        let changes = "RMSSD vs yesterday: difference -7.0 ms, percent_change -14.6%"
        let sources = GroundingSources(appData: [changes])
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: "Your RMSSD is 7 ms lower, down 14.6%.", sources: sources).map(\.text), [])
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: "Your RMSSD is 9 ms lower.", sources: sources).map(\.text), ["9"])
    }

    /// An average the model computed itself is not a value it was given: it
    /// has to come from analyze_data.
    func testAnAverageTheModelComputedIsNotGrounded() {
        let week = #"{"value":[{"overnight_nadir_hr_bpm":47},{"overnight_nadir_hr_bpm":52},{"overnight_nadir_hr_bpm":55}]}"#
        XCTAssertEqual(ungrounded("Your nadir averaged 51.3 bpm.", [week]), ["51.3"])
    }

    func testDatesTimesYearsAndCountsAreNotChecked() {
        XCTAssertEqual(ungrounded("On February 20, 2026 at 3:14 am you did 2 workouts; on the 3rd you rested.", []), [])
        XCTAssertEqual(ungrounded("Compare with Feb 20 and 2026-02-20.", []), [])
    }

    /// Clock times and dates in the turn's data are not values: the minutes
    /// of "12:44" do not ground a nadir of 44.
    func testClockTimesAndDatesInTheDataGroundNothing() {
        XCTAssertEqual(ungrounded("Your nadir was 44 bpm.", ["Current time 12:44 on 2026-02-20"]), ["44"])
        XCTAssertEqual(ungrounded("Your TSB is -17.2.", [#"{"tsb":-17.2}"#]), [])
    }

    /// General guidance is not a claim about the user's data.
    func testGeneralNormsAreNotChecked() {
        XCTAssertEqual(ungrounded("Adults typically need 7 to 9 hours of sleep. Your nadir was 53 bpm.", [lastNight]), [])
    }

    /// A norm is exempt only in a clause about people in general. A clause
    /// on the user's own data is checked, whatever marker the sentence has.
    func testANormMarkerDoesNotExemptTheUsersOwnNumbers() {
        let reported = "Your RMSSD averaged 62 ms this week, so I recommend an easy day."
        XCTAssertEqual(ungrounded(reported, []), ["62"])
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck(reported), "the user's number is held for the check")
        XCTAssertEqual(ungrounded(reported, [#"{"mean_rmssd_ms":62.1}"#]), [])
        XCTAssertEqual(ungrounded("Your RMSSD of 62 ms is in the normal range.", []), ["62"])
        XCTAssertEqual(ungrounded("Adults typically have an RMSSD of 20 to 50 ms, but yours was 62 ms last night.", []), ["62"])
        XCTAssertEqual(ungrounded("Adults typically need 7 to 9 hours; last night you slept 5.5 hours.", []), ["5.5"])
    }

    /// A norm word does not exempt a number said about "you": "typically you
    /// sit at 80 ms" and "80 ms is typical for you" are the user's data. Advice
    /// to the user ("you should aim for", "we recommend you get") stays a norm.
    func testANormSaidAboutYouIsChecked() {
        XCTAssertEqual(ungrounded("Typically you sit at 80 ms overnight.", []), ["80"])
        XCTAssertEqual(ungrounded("Research puts an RMSSD of 80 ms as typical for you.", []), ["80"])
        XCTAssertEqual(ungrounded("Research shows you're usually at 80 ms.", []), ["80"])
        XCTAssertEqual(ungrounded("Typically you sit at 80 ms overnight.", [#"{"rmssd_ms":80}"#]), [])
        XCTAssertEqual(ungrounded("Adults typically need 7 to 9 hours, so you should aim for 480 minutes.", []), [])
        XCTAssertEqual(ungrounded("Research suggests you'd benefit from 30 minutes of zone 2.", []), [])
        XCTAssertEqual(ungrounded("Guidelines recommend that you get 150 minutes of moderate exercise a week.", []), [])
        XCTAssertEqual(ungrounded("Studies recommend you do 2 sessions of strength work weekly.", []), [])
        XCTAssertEqual(ungrounded("Research shows that if you sleep under 6 hours, RMSSD falls about 15%.", []), [])
        XCTAssertEqual(ungrounded("Most adults, like you, have an RMSSD of 20 to 50 ms.", []), [])
    }

    /// Advice exempts only what it advises: the numbers after "recommend" or
    /// "aim for". A number before it in the same clause is the user's.
    func testAdviceExemptsOnlyTheNumbersItAdvises() {
        XCTAssertEqual(ungrounded("With RMSSD at 25 ms I recommend an easy day.", []), ["25"])
        XCTAssertEqual(ungrounded("RMSSD 25 ms, aim for an early night.", []), ["25"])
        XCTAssertEqual(ungrounded("Aim for 8 hours tonight.", []), [])
        XCTAssertEqual(ungrounded("Get the recommended 150 minutes of easy running a week.", []), [])
    }

    func testAPureNormIsStillExempt() {
        let norm = "Adults typically have an RMSSD of 20 to 50 ms."
        XCTAssertEqual(ungrounded(norm, []), [])
        XCTAssertFalse(StreamTextBuffer.statesANumberToCheck(norm), "a norm is not held")
        XCTAssertEqual(ungrounded("Most people your age have an RMSSD of 30 to 50 ms.", []), [], "a norm's population is not the user's data")
        XCTAssertEqual(ungrounded("Your nadir was 53 bpm, while adults typically sit at 50 to 70 bpm.", [lastNight]), [])
    }

    // MARK: - Digits in other scripts

    /// Arabic-Indic and fullwidth digits are read as the numbers they write:
    /// checked, held, and grounded when the data holds the value.
    func testDigitsInOtherScriptsAreCheckedAndGrounded() {
        XCTAssertEqual(ungrounded("Your RMSSD was ٦٢ ms.", []), ["62"])
        XCTAssertEqual(ungrounded("Your RMSSD was ٦٢ ms.", [#"{"rmssd_ms":62}"#]), [])
        XCTAssertEqual(ungrounded("Your RMSSD was ٦٢٫٥ ms.", [#"{"rmssd_ms":62}"#]), ["62.5"])
        XCTAssertEqual(ungrounded("Your RMSSD was ٦٢٫٥ ms.", [#"{"rmssd_ms":62.5}"#]), [])
        XCTAssertEqual(ungrounded("Its active time was ٤٬٠٩٠ seconds.", [#"{"active_sec":4090}"#]), [])
        XCTAssertEqual(ungrounded("Your RMSSD was ６２ ms.", []), ["62"])
        XCTAssertEqual(ungrounded("Your RMSSD was ６２．５ ms.", [#"{"rmssd_ms":62.5}"#]), [])
        XCTAssertEqual(ungrounded("Your RMSSD was 62 ms.", ["RMSSD ٦٢ ms"]), [], "a source in Arabic-Indic digits grounds too")
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck("Your nadir was ٤١٫٣ bpm."))
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck("Your nadir was ４１．３ bpm."))
        let reply = "Your nadir was ٤٩ bpm. You slept well."
        let numbers = ReplyNumberGrounding.ungrounded(in: reply, sources: GroundingSources(toolResults: [lastNight]))
        XCTAssertEqual(numbers.map(\.text), ["49"])
        XCTAssertEqual(ReplyGroundingCheck.removingSentences(stating: numbers, from: reply), "You slept well.")
    }

    func testDigitFoldingReadsEveryScriptAsASCII() {
        XCTAssertEqual(DigitFolding.folded("٦٢٫٥ and ６２．５ and 𝟔𝟐"), "62.5 and 62.5 and 62")
        XCTAssertEqual(DigitFolding.folded("RMSSD 52,8 ms、良い。"), "RMSSD 52,8 ms、良い。")
        XCTAssertEqual(DigitFolding.folded("٬ alone"), "٬ alone", "a separator not between digits is left as written")
    }

    /// Replies the check sent back in a simulated run although every number
    /// in them was the data's: a thousands separator, a day in a date range,
    /// a period label, a count of the nights returned, and paces with their
    /// percent change.
    func testCorrectRepliesTheCheckUsedToRejectPass() {
        XCTAssertEqual(ungrounded("Its active time was 4,090 seconds.", [#"{"active_sec":4090}"#]), [])
        XCTAssertEqual(ungrounded("Tu RMSSD fue 52,8 ms.", [#"{"rmssd_ms":52.8}"#]), [])
        XCTAssertEqual(ungrounded("There were no workouts between January 19 and 25.", []), [])
        XCTAssertEqual(ungrounded("HRV 52.8 ms, above your 30-day average of 44.9 ms.", [#"{"rmssd_ms":52.8,"mean":44.9}"#]), [])
        let nights = "{\"value\":[" + Array(repeating: #"{"bedtime":"22:41"}"#, count: 26).joined(separator: ",") + "]}"
        XCTAssertEqual(ungrounded("Your average bedtime across 26 nights was about 10:49 PM.", [nights]), [])
        let runs = #"{"period_a":{"mean":333.65},"period_b":{"mean":318.75}}"#
        XCTAssertEqual(ungrounded("Your runs averaged 8:33 /mi in March vs 8:57 /mi in December, about 4.5% faster.", [runs]), [])
        XCTAssertEqual(ungrounded("Your pace was 9:07 /mi.", ["current pace 9:07 /mi"]), [], "a pace the data writes out grounds the same pace")
    }

    /// A spoken "about" rounds: "about 820 feet" from 818 ft is the data's,
    /// "about 900 feet" is not, and an unmarked 820 keeps whole-foot precision.
    func testAnApproximateRoundNumberGroundsAtItsRounding() {
        let ahead = ["on Lighthouse Road, approaching Chapel Street in 818 ft"]
        XCTAssertEqual(ungrounded("Chapel Street is in about 820 feet.", ahead), [])
        XCTAssertEqual(ungrounded("Chapel Street is in about 900 feet.", ahead), ["900"])
        XCTAssertEqual(ungrounded("Chapel Street is in 820 feet.", ahead), ["820"])
    }

    /// The same rules still catch what the data doesn't hold.
    func testCountsAndPacesTheDataDoesNotHoldAreCaught() {
        let nights = "{\"value\":[" + Array(repeating: #"{"bedtime":"22:41"}"#, count: 26).joined(separator: ",") + "]}"
        XCTAssertEqual(ungrounded("You logged 27 nights.", [nights]), ["27"])
        XCTAssertEqual(ungrounded("Your runs averaged 7:50 /mi.", [#"{"mean":318.75}"#]), ["7:50 /mi"])
        XCTAssertEqual(ungrounded("It took 4,190 seconds.", [#"{"active_sec":4090}"#]), ["4,190"])
    }

    func testOnlyTheSentencesStatingInventedNumbersAreCut() {
        let numbers = ReplyNumberGrounding.ungrounded(in: "Your nadir was 49 bpm. You slept well.", sources: GroundingSources(toolResults: [lastNight]))
        XCTAssertEqual(ReplyGroundingCheck.removingSentences(stating: numbers, from: "Your nadir was 49 bpm. You slept well."), "You slept well.")
        XCTAssertEqual(ReplyNumberGrounding.replySentences("RMSSD 32.0 ms. Good."), ["RMSSD 32.0 ms.", " Good."])
    }

    // MARK: - Every shape of a stated number

    /// Japanese and Chinese write a number straight after a word: it is
    /// checked, held, grounded in its unit, and its sentence alone is cut.
    /// Dates and clock times are not checked.
    func testNumbersAfterKanaAndHanAreChecked() {
        let japanese = "昨夜のRMSSDは85msで、最低心拍数は41bpmでした。"
        XCTAssertEqual(ungrounded(japanese, []), ["85", "41"])
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck(japanese))
        XCTAssertEqual(ungrounded(japanese, [#"{"rmssd_ms":85,"nadir_bpm":41}"#]), [])
        XCTAssertEqual(ungrounded("昨晚的RMSSD为85毫秒。", []), ["85"])
        XCTAssertEqual(ungrounded("昨夜は7時間30分眠りました。", [#"{"total_sleep_minutes":450}"#]), [])
        XCTAssertEqual(ungrounded("走行距離は3.96kmでした。", [#"{"distance_m":3960}"#]), [])
        XCTAssertEqual(ungrounded("2026年11月30日の22時41分に記録しました。", []), [])
        let reply = "最低心拍数は41bpmでした。よく眠れました。"
        let numbers = ReplyNumberGrounding.ungrounded(in: reply, sources: .none)
        XCTAssertEqual(ReplyGroundingCheck.removingSentences(stating: numbers, from: reply), "よく眠れました。")
    }

    /// A digit glued to a Latin or Greek letter is part of a name, not a value.
    func testDigitsInNamesAreNotRead() {
        let reply = "Your Polar H10 put DFA α1 at 0.75 and SpO2 at 96%, unlike v3 or COVID-19."
        XCTAssertEqual(ungrounded(reply, []), ["0.75", "96"])
        XCTAssertEqual(ungrounded(reply, [#"{"dfa_alpha1":0.75,"spo2_percent":96}"#]), [])
    }

    /// A minus is part of the value: it grounds only on the same signed value.
    func testASignedNumberIsCheckedWithItsSign() {
        XCTAssertEqual(ungrounded("Your TSB is -17.2.", []), ["-17.2"])
        XCTAssertEqual(ungrounded("Your TSB is -17.2.", [#"{"tsb":17.2}"#]), ["-17.2"])
        XCTAssertEqual(ungrounded("Your TSB is -30.", []), ["-30"])
        XCTAssertEqual(ungrounded("Your TSB is −30.", [#"{"tsb":-30}"#]), [])
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck("Your TSB is -5."))
        XCTAssertEqual(ungrounded("Your HRV is -23% versus baseline.", []), ["-23"])
        XCTAssertEqual(ungrounded("Your HRV is -23% versus baseline.", [#"{"change_percent":-23}"#]), [])
        XCTAssertEqual(ungrounded("Your RMSSD fell from 65 ms to 50 ms, -23%.", [#"{"from":65,"to":50}"#]), [])
    }

    /// Both ends of a hyphen or en-dash range are stated, in the unit after it.
    func testBothEndsOfARangeAreChecked() {
        XCTAssertEqual(ungrounded("Your heart rate sat at 150-160 bpm.", []), ["150", "160"])
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck("Your heart rate sat at 150-160 bpm."))
        XCTAssertEqual(ungrounded("Your heart rate sat at 150–160 bpm.", [#"{"low":150,"high":160}"#]), [])
        XCTAssertEqual(ungrounded("Your heart rate sat at 150-165 bpm.", [#"{"low":150,"high":160}"#]), ["165"])
        XCTAssertEqual(ungrounded("Your walks were 3.2-3.96 mi.", [#"{"a_m":5150,"b_m":6373}"#]), [])
        XCTAssertEqual(ungrounded("Between Feb 20-25 and on 2026-02-20 you rested 2-3 days.", []), [])
    }

    /// A number before a rate's slash is stated; a date or a reading such
    /// as 120/80 is not.
    func testANumberBeforeARateSlashIsChecked() {
        XCTAssertEqual(ungrounded("Your peak was 172/min.", []), ["172"])
        XCTAssertEqual(ungrounded("Your peak was 172/min.", [#"{"max_hr_bpm":172}"#]), [])
        XCTAssertEqual(ungrounded("You had 12/h arousals.", []), ["12"])
        XCTAssertEqual(ungrounded("You rested on 11/30 and 12/1, at 120/80.", []), [])
    }

    // MARK: - Voice

    /// Voice speaks a sentence once it is published, unless it states a
    /// number: that waits for the end-of-round check against the turn's data.
    func testVoiceHoldsASentenceWithANumberUntilTheCheck() {
        let viewModel = makeViewModel()
        let reply = ChatTurn(role: .assistant, text: "", providerID: .openai)
        viewModel.turns = [ChatTurn(role: .user, text: "How was my night?"), reply]
        let buffer = StreamTextBuffer(owner: viewModel, turnID: reply.id)
        buffer.append(chunk: "You slept well.", thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        XCTAssertEqual(viewModel.speakableTextCursor[reply.id], viewModel.turns.last?.text.count, "a sentence with no number is spoken at once")
        let released = viewModel.speakableTextCursor[reply.id]
        buffer.append(chunk: " Your nadir was 41.3 bpm.", thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        XCTAssertEqual(viewModel.speakableTextCursor[reply.id], released, "a sentence stating a number is not spoken before the check")
    }

    // MARK: - The tool loop

    /// A chat over the app's services, or over `consent` in place of the
    /// app's consent when one is given.
    private func makeViewModel(consent: ProviderConsentTracker? = nil) -> AssistantViewModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplyNumberGroundingTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary and may never have been created.
            }
        }
        let dependencies: AppDependencies
        if let consent {
            dependencies = AppDependencies()
            dependencies.overrides.providerConsentTracker = consent
        } else {
            dependencies = .current
        }
        return AssistantViewModel(
            services: ChatServices(dependencies),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
    }

    /// Consent to OpenAI, kept in a defaults suite of the test's own rather
    /// than the app's.
    private func openAIConsent() throws -> ProviderConsentTracker {
        let suiteName = "ReplyNumberGroundingTests.\(UUID().uuidString)"
        let consent = ProviderConsentTracker(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        consent.acknowledge(.openai)
        return consent
    }

    private func run(
        _ rounds: [[AIStreamEvent]],
        history: [ChatTurn] = [ChatTurn(role: .user, text: "What was my lowest heart rate this week?")]
    ) async throws -> (reply: String, sent: SentMessages) {
        let flags = FeatureFlags.shared
        let wasOn = flags.value(for: .providerOpenAIEnabled)
        flags.set(true, for: .providerOpenAIEnabled)
        let consent = try openAIConsent()
        addTeardownBlock { flags.set(wasOn, for: .providerOpenAIEnabled) }
        let viewModel = makeViewModel(consent: consent)
        let reply = ChatTurn(role: .assistant, text: "", providerID: .openai)
        viewModel.turns = history + [reply]
        let sent = SentMessages()
        let registry = FactResolverRegistry { Date() }
        registry.register(NightlyHeartRateNamespace())
        try await viewModel.tools.runToolUseLoop(
            provider: SequencedRoundsProvider(rounds: rounds, sent: sent), model: AppleFoundationProvider.model,
            outbound: history, systemPrompt: "", tools: [], factRegistries: .serving(registry), turnID: reply.id
        )
        return (viewModel.turns.last?.text ?? "", sent)
    }

    /// A number only Flo's own earlier reply holds is not data: repeating it
    /// with no lookup this turn is asked again.
    func testANumberOnlyAnEarlierReplyHoldsIsReasked() async throws {
        let history = [
            ChatTurn(role: .user, text: "How was last night?"),
            ChatTurn(role: .assistant, text: "Your RMSSD was 61 ms.", providerID: .openai),
            ChatTurn(role: .user, text: "And the night before?")
        ]
        let (reply, sent) = try await run([[.textDelta("Your RMSSD was 61 ms again."), .done], [.textDelta("Sleep looked steady."), .done]], history: history)
        XCTAssertEqual(sent.requests.count, 2, "the earlier reply's number was taken as data")
        XCTAssertEqual(reply, "Sleep looked steady.")
    }

    private let lookup: [AIStreamEvent] = [.toolUse(id: "1", name: "lookup_fact", inputJSON: #"{"key":"nightly.heart_rate"}"#), .done]

    func testAnInventedNumberIsReaskedAndTheGroundedAnswerShown() async throws {
        let (reply, sent) = try await run([lookup, [.textDelta("Your lowest was 41.3 bpm."), .done], [.textDelta("Your lowest was 47 bpm."), .done]])
        XCTAssertEqual(reply, "Your lowest was 47 bpm.")
        XCTAssertEqual(sent.requests.count, 3)
        let reask = sent.requests.dropFirst(2).first?.last { $0.role == .user }?.text ?? ""
        XCTAssertTrue(reask.contains("41.3"), "the re-ask names the number: \(reask)")
    }

    /// A sentence stating a number waits, off the chat and out of the saved
    /// conversation, until the turn's grounding check has passed, as voice
    /// waits for it: the invented 41.3 is never on screen, even for a
    /// moment before the re-ask withdraws it. Text with no number still
    /// streams.
    func testAnInventedNumberIsNeverShownWhileTheReplyStreams() async throws {
        let flags = FeatureFlags.shared
        let wasOn = flags.value(for: .providerOpenAIEnabled)
        flags.set(true, for: .providerOpenAIEnabled)
        let consent = try openAIConsent()
        addTeardownBlock { flags.set(wasOn, for: .providerOpenAIEnabled) }
        let viewModel = makeViewModel(consent: consent)
        let question = ChatTurn(role: .user, text: "What was my lowest heart rate this week?")
        let reply = ChatTurn(role: .assistant, text: "", providerID: .openai)
        viewModel.turns = [question, reply]
        let seen = PublishedReplies()
        let invented: [AIStreamEvent] = [.textDelta("You slept well. "), .textDelta("Your weekly nadir was 41.3 bpm. "), .textDelta("Rest today."), .done]
        let provider = PacedRoundsProvider(rounds: [lookup, invented, [.textDelta("Your lowest was 47 bpm."), .done]], sent: SentMessages()) {
            seen.texts.append(viewModel.turns.last?.text ?? "")
            seen.saved.append(viewModel.store.load().last?.text ?? "")
        }
        let registry = FactResolverRegistry { Date() }
        registry.register(NightlyHeartRateNamespace())
        try await viewModel.tools.runToolUseLoop(
            provider: provider, model: AppleFoundationProvider.model,
            outbound: [question], systemPrompt: "", tools: [], factRegistries: .serving(registry), turnID: reply.id
        )
        XCTAssertTrue(seen.texts.contains { $0.hasPrefix("You slept well.") }, "text with no number streams: \(seen.texts)")
        for text in seen.texts + seen.saved {
            XCTAssertFalse(text.contains("41.3"), "shown or saved before the check: \(text)")
        }
        XCTAssertEqual(viewModel.turns.last?.text, "Your lowest was 47 bpm.")
    }

    func testANumberStillInventedAfterTheReaskIsCut() async throws {
        let invented: [AIStreamEvent] = [.textDelta("Your lowest was 41.3 bpm. Sleep looked steady."), .done]
        let (reply, sent) = try await run([lookup, invented, invented])
        XCTAssertEqual(reply, "Sleep looked steady.")
        XCTAssertEqual(sent.requests.count, 3)
    }

    /// The closing pass after the tool budget is spent is checked like any
    /// other reply: it is not re-asked, so a sentence stating a number the
    /// turn's data does not hold is cut before it is shown or spoken.
    func testTheClosingPassAfterTheToolBudgetIsGrounded() async throws {
        let calls = (1 ... AssistantToolRunner.maxToolCallsPerTurn + 1).map {
            AIStreamEvent.toolUse(id: "\($0)", name: "lookup_fact", inputJSON: #"{"key":"nightly.heart_rate"}"#)
        }
        let invented: [AIStreamEvent] = [.textDelta("Your lowest was 41.3 bpm. Sleep looked steady."), .done]
        let (reply, sent) = try await run([calls + [.done], invented])
        XCTAssertEqual(reply, "Sleep looked steady.")
        XCTAssertEqual(sent.requests.count, 2, "the closing pass is not asked again")
    }
}

/// What the chat showed, and what the saved conversation held, after each
/// streamed event.
@MainActor
final class PublishedReplies {
    var texts: [String] = []
    var saved: [String] = []
}

/// `SequencedRoundsProvider`, pausing past the chat's publish throttle after
/// each event and then calling `afterEachEvent`, so a test sees every state
/// the reply passes through.
struct PacedRoundsProvider: AIProvider {
    let rounds: [[AIStreamEvent]]
    let sent: SentMessages
    let afterEachEvent: @MainActor @Sendable () -> Void
    var id: ProviderID { .openai }
    var availableModels: [ModelOption] { [AppleFoundationProvider.model] }
    var requiresKey: Bool { false }
    var isAvailable: Bool { true }

    func send(
        messages: [ChatTurn], model _: ModelOption, contextRendered _: String, systemPrompt _: String,
        tools _: [ToolSpec], toolRounds _: [[ToolExchange]]
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        let (rounds, sent, afterEachEvent) = (rounds, sent, afterEachEvent)
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                let index = sent.requests.count
                sent.requests.append(messages)
                for event in index < rounds.count ? rounds[index] : [.done] {
                    continuation.yield(event)
                    try? await Task.sleep(for: .milliseconds(40))
                    afterEachEvent()
                }
                continuation.finish()
            }
        }
    }
}

// MARK: - Unit words in the app's languages

extension ReplyNumberGroundingTests {
    private var night: [String] {
        [#"{"total_sleep_minutes":450,"distance_m":6759,"elevation_gain_m":250,"efficiency_ratio":0.92}"#]
    }

    /// Flo replies in the user's language: a unit word in any of the app's
    /// languages converts from the stored value as its English word does.
    func testUnitWordsInTheAppsLanguagesConvertAsInEnglish() {
        let replies = [
            "Du hast 7,5 Stunden geschlafen.", "Tu as dormi 7,5 heures.", "Dormiste 7,5 horas.", "Hai dormito 7,5 ore.",
            "Je sliep 7,5 uur.", "Du sov 7,5 timer.", "Du sov 7,5 timmar.", "Nukuit 7,5 tuntia.", "Вы спали 7,5 часов.",
            "نمت 7,5 ساعات.", "Du hast 7 Stunden 30 Minuten geschlafen.", "Вы спали 7 ч 30 мин.", "你睡了7个小时30分钟。",
            "Du bist 4,2 Meilen gelaufen.", "Du bist 820 Fuß gestiegen.", "Deine Effizienz lag bei 92 Prozent."
        ]
        for reply in replies {
            XCTAssertEqual(ungrounded(reply, night), [], reply)
        }
    }

    /// And no further: a duration the data does not hold is still caught,
    /// and a small number before another language's unit word is a
    /// measurement, not a count, unless the word is an hour's.
    func testALocalizedUnitConvertsNoFurtherThanItsEnglishWord() {
        XCTAssertEqual(ungrounded("Du hast 6,5 Stunden geschlafen.", night), ["6,5"])
        XCTAssertEqual(ungrounded("Tu as couru 9 kilomètres.", night), ["9"])
        XCTAssertEqual(ungrounded("Вы пробежали 9 километров.", night), ["9"])
        XCTAssertEqual(ungrounded("Du hast 7 Stundenpläne.", night), [], "a word that only starts like a unit is not one")
    }

    /// "À 7 heures", "om 7 uur", "в 7 часов" are as often a time of day as
    /// seven hours: a small whole number before another language's hour
    /// word stays a count, so a correct wake time is not cut. A fraction,
    /// or a number above 12, is checked in hours.
    func testASmallNumberBeforeAnHourWordIsACount() {
        for reply in ["Tu t'es réveillé à 5 heures.", "Je werd om 5 uur wakker.", "Вы проснулись в 5 часов.", "Tu t'es réveillé vers 6 heures."] {
            XCTAssertEqual(ungrounded(reply, night), [], reply)
        }
        XCTAssertEqual(ungrounded("Tu as dormi 9,5 heures.", night), ["9,5"])
        XCTAssertTrue(ungrounded("Ton temps de sommeil est passé à 8,5 heures.", night).contains("8,5"))
        XCTAssertTrue(ungrounded("Ta dette de sommeil est montée à 14 heures.", night).contains("14"))
    }

    /// After a word that only ever opens a time of day ("klockan", "kello",
    /// "alle ore"), a number is the clock's. Any number after a word that
    /// also opens other phrases ("à", "в", "a las") is checked.
    func testOnlyAPlainClockTimeIsExempt() {
        for reply in [
            "Du bist um 23 Uhr ins Bett gegangen.",
            "Du somnade klockan 23 och sov gott.", "Du somnade klockan 23.30.", "Du gikk til sengs klokken 23 og sov godt.",
            "Menit nukkumaan kello 23,30 ja nukuit hyvin.", "Du la deg kl. 23.",
            "Sei andato a letto alle ore 23.", "Sei andato a letto alle ore 23 e hai dormito bene."
        ] {
            XCTAssertEqual(ungrounded(reply, night), [], reply)
        }
        XCTAssertTrue(ungrounded("Tu frecuencia cardíaca llegó a las 165 pulsaciones por minuto.", night).contains("165"))
        XCTAssertEqual(ungrounded("Nel 2024 ora dormi meglio.", night), [], "a year before Italian \"ora\" (now) is a year")
        XCTAssertTrue(ungrounded("Ton score de sommeil est passé à 81.", night).contains("81"))
        XCTAssertTrue(ungrounded("Ton TSB est remonté à 18.", night).contains("18"))
        XCTAssertTrue(ungrounded("Ваша ВСР была выше в 18 из 30 ночей.", night).contains("18"))
        XCTAssertTrue(ungrounded("Tu as dormi 7 h 50.", night).contains("50"))
    }
}

// MARK: - Spelled numbers, months and scales

extension ReplyNumberGroundingTests {
    /// Voice mode spells numbers out: they are held, checked and cut as
    /// digits are.
    func testASpelledOutNumberIsHeldCheckedAndCut() {
        XCTAssertEqual(ungrounded("Your RMSSD was sixty-two milliseconds.", []), ["62"])
        XCTAssertEqual(ungrounded("Your RMSSD was sixty-two milliseconds.", [#"{"rmssd_ms":62}"#]), [])
        XCTAssertEqual(ungrounded("Your TSB is negative thirty-one point seven.", [#"{"tsb":-31.7}"#]), [])
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck("Your nadir was forty-one beats per minute."))
        let reply = "Your nadir was forty-nine beats per minute. You slept well."
        let numbers = ReplyNumberGrounding.ungrounded(in: reply, sources: GroundingSources(toolResults: [lastNight]))
        XCTAssertEqual(ReplyGroundingCheck.removingSentences(stating: numbers, from: reply), "You slept well.")
    }

    /// Voice does not speak a spelled-out number before the check either.
    func testVoiceHoldsASpelledOutNumberUntilTheCheck() {
        let viewModel = makeViewModel()
        let reply = ChatTurn(role: .assistant, text: "", providerID: .openai)
        viewModel.turns = [ChatTurn(role: .user, text: "How was my night?"), reply]
        let buffer = StreamTextBuffer(owner: viewModel, turnID: reply.id)
        buffer.append(chunk: "You slept well.", thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        let released = viewModel.speakableTextCursor[reply.id]
        buffer.append(chunk: " Your nadir was forty-one point three beats per minute.", thisRoundIsEmpty: true)
        buffer.flush(force: true, thisRoundIsEmpty: true)
        XCTAssertEqual(viewModel.speakableTextCursor[reply.id], released, "a spelled-out number was spoken before the check")
        XCTAssertEqual(viewModel.turns.last?.text, "You slept well.", "a spelled-out number was shown before the check")
    }

    /// Only a whole month word beside a day makes a date: "may" the verb,
    /// "decreased" and "marks" do not, and a number too large for a day is
    /// stated wherever a month stands.
    func testOnlyAMonthBesideADayMakesADate() {
        XCTAssertEqual(ungrounded("A TSB of -17 may mean you are fatigued.", []), ["-17"])
        XCTAssertEqual(ungrounded("Your HRV of 24 may mean you are fatigued.", []), ["24"])
        XCTAssertEqual(ungrounded("Your HRV decreased 18% this week.", []), ["18"])
        XCTAssertEqual(ungrounded("Your score of 72 marks a rebound.", []), ["72"])
        XCTAssertEqual(ungrounded("In March 72 was your best score.", []), ["72"])
        XCTAssertEqual(ungrounded("Your best nights were 17 May and Sept. 23, then Dec 4 to 9.", []), [])
    }

    /// A score out of a scale of 5, 10 or 100 states the score and not the
    /// scale; a slash before any other number is a date.
    func testADropMayBeSaidAsItsSize() {
        let trend = #"{"value":{"change":-46,"slope_per_week":-0.66,"min":-17.2,"percent_change":-14.5}}"#
        let stated = { ReplyNumberGrounding.ungrounded(in: $0, sources: GroundingSources(toolResults: [trend])).map(\.text) }
        XCTAssertEqual(stated("Your bedtime moved 46 minutes earlier, 0.66 minutes a week, 14.5% lower."), [])
        XCTAssertEqual(stated("Your lowest was 17.2 degrees."), ["17.2"])
    }

    func testAScoreOutOfAScaleIsStated() {
        XCTAssertEqual(ungrounded("Your readiness was 81/100.", []), ["81"])
        XCTAssertEqual(ungrounded("Your readiness was 81/100.", [#"{"readiness":81}"#]), [])
        XCTAssertEqual(ungrounded("You rated the morning 4/5 feeling.", []), ["4"])
        XCTAssertEqual(ungrounded("Your sleep scored 8.5 / 10.", [#"{"sleep_score":8.5}"#]), [])
        XCTAssertEqual(ungrounded("Your score was 72 out of 100.", []), ["72"])
        XCTAssertTrue(StreamTextBuffer.statesANumberToCheck("You felt 4/5 this morning."))
        XCTAssertEqual(ungrounded("You rested on 11/30.", []), [])
    }

    /// A workout coaching line is checked against the prompt and live
    /// context it was given: a sentence stating a number they do not hold
    /// is not spoken, nor quoted by the chat's report item.
    func testACoachingLineSaysOnlyTheNumbersItsDataHolds() {
        let sources = ["Mile 3 split.", "Heart rate: 152 bpm"]
        let line = "Heart rate 152 bpm. Your HRV is 61 ms. Keep going."
        XCTAssertEqual(VoiceConversationController.groundedCoachLine(line, sources: sources), "Heart rate 152 bpm. Keep going.")
        let controller = VoiceConversationController(services: VoiceServices(AppDependencies()))
        defer { controller.stopSynthesizer() }
        controller.interjectionGroundingSources = sources
        controller.ingestInterjectionDelta("Heart rate 152 bpm. Your HRV is 61 ms. Keep")
        controller.ingestInterjectionDelta(" going.")
        controller.finishInterjection()
        XCTAssertEqual(controller.lastInterjectionText, "Heart rate 152 bpm. Keep going.")
    }
}
