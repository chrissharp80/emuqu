@testable import Emuqu
import os
import XCTest

/// Tests for the AssistantContextBuilder - the function that turns live app
/// state into the AI Assistant's context payload.
///
/// These tests are hermetic: they pass in plain Swift values rather than
/// touching SettingsManager.shared, the on-disk session archive, or HealthKit.
final class AssistantContextBuilderTests: XCTestCase {
    /// Capture-and-restore, not fire-and-forget.
    ///
    /// `NSTimeZone.default` is **process-global**. A class that sets it to UTC
    /// in `class setUp()` and does not put it back leaks UTC into every test
    /// class that runs after it in the same process. `LiveReadinessTests`
    /// computes "today" from `Date()` against the current calendar, so between
    /// 19:00 and midnight US-Central (when the UTC date is already tomorrow)
    /// its tests would fail.
    private static let savedDefaultTimeZone = OSAllocatedUnfairLock<TimeZone?>(initialState: nil)
    override class func setUp() {
        super.setUp()
        // Pin to UTC so any date-bucketing logic (start-of-day, day windows)
        // produces the same results everywhere this test runs.
        savedDefaultTimeZone.withLock { $0 = NSTimeZone.default }
        NSTimeZone.default = TestTimeZone.utc
    }

    override class func tearDown() {
        if let saved = savedDefaultTimeZone.withLock({ $0 }) { NSTimeZone.default = saved }
        savedDefaultTimeZone.withLock { $0 = nil }
        super.tearDown()
    }

    // MARK: - Helpers

    /// Fixed UTC anchor — all dates derive from here so the suite is deterministic.
    private static let referenceNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeSession(
        id: UUID = UUID(),
        startOffset: TimeInterval = 0,
        sessionType: SessionType = .overnight,
        recoveryScore: Double? = nil,
        sleep: SleepData? = nil,
        training: TrainingContext? = nil,
        tags: [ReadingTag] = [],
        morningFeeling: Int? = nil,
        state: HRVSession.SessionState = .complete
    ) -> HRVSession {
        var session = HRVSession(
            startDate: Self.referenceNow.addingTimeInterval(startOffset),
            tags: tags,
            sessionType: sessionType
        )
        session.endDate = Self.referenceNow.addingTimeInterval(startOffset + 600)
        session.state = state
        session.recoveryScore = recoveryScore
        session.sleepSnapshot = sleep
        session.trainingSnapshot = training
        session.morningFeeling = morningFeeling
        return session
    }

    private func makeUserSettings() -> UserSettings {
        var s = UserSettings()
        // `age` is derived from `Date()` minus birthday, so we anchor 30 years
        // ago from "now" rather than from referenceNow.
        s.birthday = Calendar.current.date(byAdding: .year, value: -30, to: Date())
        s.biologicalSex = .male
        s.fitnessLevel = .moderatelyActive
        s.typicalSleepHours = 7.5
        return s
    }

    private func makeSleep() -> SleepData {
        SleepData(
            date: Self.referenceNow,
            totalSleepMinutes: 420,
            inBedMinutes: 460,
            deepSleepMinutes: 90,
            remSleepMinutes: 80,
            awakeMinutes: 20,
            sleepEfficiency: 91,
            boundarySource: .recordingBounds
        )
    }

    private func makeTraining() -> TrainingContext {
        TrainingContext(
            atl: 60,
            ctl: 50,
            tsb: -10,
            yesterdayTrimp: 75,
            vo2Max: 48,
            daysSinceHardWorkout: 2,
            recentWorkouts: nil
        )
    }

    // MARK: - Test 1: Required fields populated from session + settings

    func testBuildProducesExpectedTopLevelFields() {
        let settings = makeUserSettings()
        let today = makeSession(recoveryScore: 7.5)

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: today,
            recentSessions: [today],
            userSettings: settings
        )

        // User profile
        XCTAssertNotNil(context.userProfile.age, "age should be derived from birthday")
        XCTAssertEqual(context.userProfile.biologicalSex, "Male")
        XCTAssertEqual(context.userProfile.fitnessLevel, "Moderately Active")
        XCTAssertEqual(context.userProfile.typicalSleepHours, 7.5)

        // Today's session present
        XCTAssertNotNil(context.today)
        XCTAssertEqual(context.today?.id, today.id)
        XCTAssertEqual(context.today?.recoveryScore, 7.5)
        XCTAssertEqual(context.today?.sessionType, "overnight")

        // Yesterday is nil when not provided
        XCTAssertNil(context.yesterday)
        XCTAssertNil(context.yesterdayDiagnostic)

        // Recent contains today
        XCTAssertEqual(context.recent.count, 1)
        XCTAssertEqual(context.recent.first?.recoveryScore, 7.5)
    }

    // MARK: - Test 2: Optional fields omitted when not available

    func testOptionalSleepAndTrainingAreOmittedWhenAbsent() {
        let settings = makeUserSettings()
        let session = makeSession(recoveryScore: 6.0) // no sleep, no training

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: session,
            recentSessions: [session],
            userSettings: settings
        )

        XCTAssertNotNil(context.today)
        XCTAssertNil(context.today?.sleep, "Sleep snapshot should be omitted when no sleep data is attached")
        XCTAssertNil(context.today?.training, "Training snapshot should be omitted when no training data is attached")
        XCTAssertNil(context.today?.vitals, "Vitals snapshot should be omitted when no vitals data is attached")
        XCTAssertNil(context.analysisSummary, "Analysis summary should be omitted when analysisResult is nil")
        XCTAssertNil(context.baselines)
        XCTAssertNil(context.trends7Day)
        XCTAssertNil(context.trends30Day)
    }

    func testOptionalFieldsArePopulatedWhenAvailable() {
        let settings = makeUserSettings()
        let sleep = makeSleep()
        let training = makeTraining()
        let session = makeSession(recoveryScore: 8.0, sleep: sleep, training: training)

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: session,
            recentSessions: [session],
            userSettings: settings
        )

        XCTAssertNotNil(context.today?.sleep)
        XCTAssertEqual(context.today?.sleep?.totalSleepMinutes, 420)
        XCTAssertEqual(context.today?.sleep?.deepSleepMinutes, 90)
        XCTAssertEqual(context.today?.sleep?.awakeMinutes, 20)

        XCTAssertNotNil(context.today?.training)
        XCTAssertEqual(context.today?.training?.atl, 60)
        XCTAssertEqual(context.today?.training?.ctl, 50)
        XCTAssertEqual(context.today?.training?.tsb, -10)
        XCTAssertEqual(context.today?.training?.daysSinceHardWorkout, 2)
    }

    // MARK: - Test 3: 14-day session window cap

    func testRecentSessionWindowIsCappedAt14() {
        let settings = makeUserSettings()
        // 20 sessions, one per day stretching back from the anchor.
        let sessions: [HRVSession] = (0 ..< 20).map { i in
            makeSession(startOffset: -Double(i) * 86400, recoveryScore: Double(i))
        }

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: sessions.first,
            recentSessions: sessions,
            userSettings: settings
        )

        XCTAssertEqual(context.recent.count, 14, "Recent session list must be capped at 14 entries")
        // Newest first
        let dates = context.recent.map(\.date)
        let sortedDesc = dates.sorted(by: >)
        XCTAssertEqual(dates, sortedDesc, "Recent sessions should be sorted newest-first")
    }

    func testRecentSessionWindowFiltersIncompleteSessions() {
        let settings = makeUserSettings()
        let complete1 = makeSession(startOffset: 0, recoveryScore: 7, state: .complete)
        let collecting = makeSession(startOffset: -86400, recoveryScore: nil, state: .collecting)
        let complete2 = makeSession(startOffset: -2 * 86400, recoveryScore: 6, state: .complete)
        let paused = makeSession(startOffset: -3 * 86400, recoveryScore: 5, state: .paused)

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: complete1,
            recentSessions: [complete1, collecting, complete2, paused],
            userSettings: settings
        )

        // Only complete + paused make it through
        XCTAssertEqual(context.recent.count, 3)
        XCTAssertFalse(context.recent.contains(where: { $0.recoveryScore == nil && $0.morningFeeling == nil }))
    }

    // MARK: - Test 4: Custom tag names propagate

    func testCustomTagNamesAreIncludedWhenPresent() {
        var settings = makeUserSettings()
        let custom = [
            ReadingTag(name: "Marathon Training", colorHex: "#112233"),
            ReadingTag(name: "Cycling Day", colorHex: "#445566")
        ]
        settings.customTags = custom
        let session = makeSession(recoveryScore: 7)

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: session,
            recentSessions: [session],
            userSettings: settings,
            customTagNames: custom.map(\.name)
        )

        XCTAssertEqual(context.userProfile.customTagNames.sorted(), ["Cycling Day", "Marathon Training"])
    }

    func testCustomTagNamesAreEmptyByDefault() {
        let settings = makeUserSettings()
        let session = makeSession(recoveryScore: 7)

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: session,
            recentSessions: [session],
            userSettings: settings
        )

        XCTAssertTrue(context.userProfile.customTagNames.isEmpty)
    }

    // MARK: - Edge cases

    func testNoSessionsProducesNilToday() {
        let settings = makeUserSettings()

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: nil,
            recentSessions: [],
            userSettings: settings
        )

        XCTAssertNil(context.today)
        XCTAssertNil(context.yesterday)
        XCTAssertTrue(context.recent.isEmpty)
        // The user profile still renders with whatever the settings provide.
        XCTAssertNotNil(context.userProfile.age)
    }

    func testYesterdaySnapshotIncludedWhenProvided() {
        let settings = makeUserSettings()
        let today = makeSession(startOffset: 0, recoveryScore: 7)
        let yesterday = makeSession(startOffset: -86400, recoveryScore: 6)

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: today,
            yesterdaySession: yesterday,
            recentSessions: [today, yesterday],
            userSettings: settings
        )

        XCTAssertNotNil(context.yesterday)
        XCTAssertEqual(context.yesterday?.id, yesterday.id)
        XCTAssertEqual(context.yesterday?.recoveryScore, 6)
    }

    // MARK: - Cloud live-state pushes today's facts

    /// With an EMPTY data block — today's recovery / HRV / sleep tool-only —
    /// a model that doesn't reliably call tools (e.g. Grok) answers "I don't
    /// have that" even with a reading present. `renderLiveStateForCloud()`
    /// leads with today's high-value facts so "how am I / why did my HRV drop
    /// last night" is answerable with no tool call.
    func testCloudLiveStatePushesTodaysRecoveryHRVAndSleep() {
        let settings = makeUserSettings()
        let timeDomain = TimeDomainMetrics(
            meanRR: 60000.0 / 55.0, sdnn: 62, rmssd: 48, pnn50: 20,
            sdsd: 43, meanHR: 55, sdHR: 5, triangularIndex: nil
        )
        let nonlinear = NonlinearMetrics(
            sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: nil,
            approxEntropy: nil, dfaAlpha1: nil, dfaAlpha2: nil, dfaAlpha1R2: nil
        )
        let analysis = HRVAnalysisResult(
            windowStart: 0, windowEnd: 500, timeDomain: timeDomain,
            frequencyDomain: nil, nonlinear: nonlinear, ansMetrics: nil,
            artifactPercentage: 2.0, cleanBeatCount: 500, analysisDate: Self.referenceNow
        )
        var today = HRVSession(
            id: UUID(), startDate: Self.referenceNow,
            endDate: Self.referenceNow.addingTimeInterval(28800),
            state: .complete, sessionType: .overnight, rrSeries: nil,
            analysisResult: analysis, artifactFlags: nil, recoveryScore: 8.1
        )
        today.sleepSnapshot = makeSleep()
        today.trainingSnapshot = makeTraining()

        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: today, recentSessions: [today], userSettings: settings
        )
        let cloud = context.renderLiveStateForCloud(now: Self.referenceNow.addingTimeInterval(28800))

        XCTAssertTrue(cloud.contains("TODAY:"), "cloud live-state must lead with today's facts — got: \(cloud)")
        XCTAssertTrue(cloud.contains("recovery 81/100"), "must include today's recovery — got: \(cloud)")
        XCTAssertTrue(cloud.contains("RMSSD 48.0"), "must include today's HRV (the exact thing that failed) — got: \(cloud)")
        XCTAssertTrue(cloud.contains("sleep 7h0m"), "must include today's sleep — got: \(cloud)")
        XCTAssertTrue(cloud.contains("Why (Emuqu's analysis of that reading)"), "cloud tool turns get Emuqu's own analysis of the reading — got: \(cloud)")
    }

    /// A night recorded five days ago must not be labelled "TODAY:" — the
    /// model would present it as this morning's score.
    func testCloudLiveStateLabelsAStaleNightByItsDate() {
        let wake = Self.referenceNow.addingTimeInterval(28800)
        let session = HRVSession(
            id: UUID(), startDate: Self.referenceNow, endDate: wake,
            state: .complete, sessionType: .overnight, rrSeries: nil,
            analysisResult: nil, artifactFlags: nil, recoveryScore: 8.1
        )
        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData,
            latestSession: session, recentSessions: [session], userSettings: makeUserSettings()
        )
        let cloud = context.renderLiveStateForCloud(now: wake.addingTimeInterval(5 * 86400))

        XCTAssertFalse(cloud.contains("TODAY:"), "a five-day-old night must not be labelled today — got: \(cloud)")
        XCTAssertTrue(cloud.contains("5 days ago"), "the stale night must carry its age — got: \(cloud)")
    }

    /// The compact render (the on-device model, the no-tools fallback) heads
    /// the latest session with the day it is from, as the cloud line does:
    /// an old night is never "today's session".
    func testCompactRenderHeadsTheLatestSessionWithItsDay() {
        let session = makeSession(recoveryScore: 8.2)
        let wake = session.endDate ?? session.startDate
        let context = ContextBuilder.build(
            services: ContextServices(.current), sharing: .allData, latestSession: session, recentSessions: [session], userSettings: makeUserSettings())
        guard let snapshot = context.today else { return XCTFail("the latest session is in the context") }
        XCTAssertEqual(AssistantContext.compactSessionHeader(snapshot, now: wake), "--- Session — TODAY ---")
        let stale = AssistantContext.compactSessionHeader(snapshot, now: wake.addingTimeInterval(4 * 86400))
        XCTAssertFalse(stale.contains("TODAY"), "a four-day-old night must not be headed today — got: \(stale)")
        XCTAssertTrue(stale.contains("4 days ago"), "the stale night's header must carry its age — got: \(stale)")
    }

    /// The compact app reference points the model at a tool the compact
    /// schema really has, so the manual is reachable: `lookup_fact` with an
    /// `app.help.lookup(<topic>)` key.
    @MainActor
    func testTheAppManualIsReachedThroughARealTool() {
        XCTAssertTrue(AppKnowledgeBase.referenceCompact.contains("`lookup_fact`"))
        XCTAssertTrue(AppKnowledgeBase.referenceCompact.contains("app.help.lookup(navigation)"))
        XCTAssertTrue(CompactToolRouter.readTools().contains { $0.name == "lookup_fact" })
    }

    /// The newest score says how old it is, so it is not presented as
    /// today's after nights without the strap.
    @MainActor
    func testTheNewestScoreCarriesItsAge() {
        let session = makeSession(recoveryScore: 8.2)
        let wake = session.endDate ?? session.startDate
        guard case let .record(fields) = RecoveryNamespace.latestScoreRecord(for: session, now: wake.addingTimeInterval(4 * 86400)) else {
            return XCTFail("a scored night resolves to a record")
        }
        guard case .integer(4)? = fields["days_ago"], case .boolean(false)? = fields["is_today"] else {
            return XCTFail("a four-day-old score must say so — got \(fields)")
        }
        guard case let .record(todays) = RecoveryNamespace.latestScoreRecord(for: session, now: wake),
              case .boolean(true)? = todays["is_today"] else {
            return XCTFail("this morning's score is today's")
        }
    }

    // MARK: - Generated capability index (progressive-disclosure menu)

    /// The index is generated from the real read-tool catalog, so it can't
    /// drift from what the model can actually call, and it carries the hard
    /// "call the tool before denying data" instruction that stops the
    /// "I don't have that" failure.
    @MainActor
    func testCapabilityIndexListsCoreDataToolsAndInstructsToolUse() {
        let index = CompactToolRouter.capabilityIndex()
        for tool in ["get_recovery", "get_hrv", "get_sleep", "get_vitals", "get_training_load", "get_workout"] {
            XCTAssertTrue(index.contains(tool), "capability index must list \(tool) — got:\n\(index)")
        }
        XCTAssertTrue(index.contains("CALL the matching tool"),
                      "index must instruct the model to call the tool before answering")
        XCTAssertTrue(index.contains("Never claim you don't have the data"),
                      "index must forbid denying data without a tool call")
    }

    /// The index must actually reach the model — injected into the cached
    /// system prefix on tool-capable providers.
    @MainActor
    func testToolModePromptInjectsCapabilityIndex() {
        let composed = AssistantSystemPrompt.composeSplit(
            for: .anthropic, services: PromptServices(.current), userFacts: "", priorSummary: nil, contextRendered: "", toolMode: true
        )
        XCTAssertTrue(composed.stable.contains("# What you can retrieve (data tools)"),
                      "tool-mode system prompt must include the generated capability index")
        XCTAssertTrue(composed.stable.contains("get_hrv"),
                      "the index in the prompt must list the HRV tool")
    }

    @MainActor
    func testNonToolModePromptOmitsDataToolIndex() {
        let composed = AssistantSystemPrompt.composeSplit(
            for: .anthropic, services: PromptServices(.current), userFacts: "", priorSummary: nil, contextRendered: "", toolMode: false
        )
        XCTAssertFalse(composed.stable.contains("# What you can retrieve (data tools)"),
                       "non-tool providers shouldn't get the data-tool index")
    }

    /// The prompts and the app reference state the score's weights as
    /// `ScoringWeights` holds them, carry no dated history, and teach neither
    /// arithmetic nor the thresholds of the app's own alerts.
    func testThePromptsReadTheWeightsFromTheScore() {
        for prompt in [AssistantSystemPrompt.base, AssistantSystemPrompt.appleBase] {
            XCTAssertTrue(prompt.contains(ScoreWeightsText.allInputs))
            XCTAssertTrue(prompt.contains(ScoreWeightsText.comeback))
            XCTAssertFalse(prompt.contains("May 2026"))
        }
        let base = AssistantSystemPrompt.base
        for taught in ["0.85", "< 2%", "up 17%", "computed from those", "six times"] {
            XCTAssertFalse(base.contains(taught), taught)
        }
        XCTAssertTrue(AppKnowledgeBase.reference.contains(ScoreWeightsText.withoutVitalsDampened))
        XCTAssertTrue(AppKnowledgeBase.referenceCompact.contains(ScoreWeightsText.allInputs))
    }

    /// The user's latest messages reach the composer as an argument, not as
    /// a value left behind by an earlier compose: a value the user stated is
    /// in the per-send half of the prompt composed with it, and in no other.
    @MainActor
    func testRecentUserMessagesAreAnArgumentOfTheCompose() {
        let stated = AssistantSystemPrompt.composeSplit(
            for: .anthropic, services: PromptServices(.current), userFacts: "", priorSummary: nil, contextRendered: "",
            recentUserMessages: ["my tsb is -8.8"]
        )
        XCTAssertTrue(stated.variable.contains("# User-stated values"), stated.variable)
        let next = AssistantSystemPrompt.composeSplit(
            for: .anthropic, services: PromptServices(.current), userFacts: "", priorSummary: nil, contextRendered: ""
        )
        XCTAssertFalse(next.variable.contains("# User-stated values"), "a compose without the messages carried them")
    }

    /// Apple's whole window is 4,096 tokens for instructions, tools,
    /// transcript and reply. The shared prompt overflowed it on its own, so
    /// Apple gets a short rebuild; its fixed part must leave room for the
    /// data, the tools and the conversation. Only the fixed part is measured:
    /// the per-send half carries whatever the app holds at the time (the
    /// training load, pending corrections, a live workout), which the
    /// shared app state left by other tests changes from run to run.
    @MainActor
    func testApplePromptFitsTheOnDeviceWindow() {
        let split = AssistantSystemPrompt.composeSplit(
            for: .anthropic, services: PromptServices(.current), userFacts: "", priorSummary: nil, contextRendered: "", voiceMode: true, toolMode: true
        )
        let composed = AssistantSystemPrompt.Composed(stable: split.stable, variable: "").combinedWithMarker
        let apple = AssistantSystemPrompt.appleInstructions(fromComposed: composed, settings: UserSettings())
        XCTAssertLessThan(AppleContextCompactor.estimateTokens(apple), 1_400, "Apple's fixed prompt must stay small — got \(apple.count) chars")
        XCTAssertTrue(apple.contains("findahelpline.com"), "the crisis reply must survive the condensing")
        XCTAssertFalse(apple.contains(AssistantSystemPrompt.toolOverlay), "the cloud tool overlay says no data is loaded, which is false for Apple")
    }

    // MARK: - Training context belongs to the session's own date

    private let contextNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func load(ctl: Double) -> TrainingContext {
        TrainingContext(atl: 10, ctl: ctl, tsb: ctl - 10, yesterdayTrimp: 0, vo2Max: nil, daysSinceHardWorkout: nil, recentWorkouts: nil)
    }

    private func session(daysAgo: Double, frozen: TrainingContext?) -> HRVSession {
        let end = contextNow.addingTimeInterval(-daysAgo * 86_400)
        var session = HRVSession(
            id: UUID(), startDate: end.addingTimeInterval(-8 * 3_600), endDate: end, state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        session.trainingSnapshot = frozen
        return session
    }

    /// A reading from five days ago without a frozen snapshot was described
    /// with today's ATL/CTL.
    func testAnOldSessionNeverBorrowsTodaysTrainingLoad() {
        let old = session(daysAgo: 5, frozen: nil)
        XCTAssertNil(ContextBuilder.trainingContext(for: old, live: load(ctl: 70), now: contextNow))
    }

    func testTodaysSessionWithoutASnapshotUsesTheLiveLoad() {
        let today = session(daysAgo: 0, frozen: nil)
        XCTAssertEqual(ContextBuilder.trainingContext(for: today, live: load(ctl: 70), now: contextNow)?.ctl, 70)
    }

    /// The load as of the reading wins over the live one, even for today.
    func testTheSessionsFrozenLoadOutranksTheLiveLoad() {
        let today = session(daysAgo: 0, frozen: load(ctl: 40))
        XCTAssertEqual(ContextBuilder.trainingContext(for: today, live: load(ctl: 70), now: contextNow)?.ctl, 40)
    }
}
