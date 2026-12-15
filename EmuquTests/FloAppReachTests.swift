@testable import Emuqu
import XCTest

/// What the coach can now do and read from the rest of the app: edit a
/// session's tags, note and feeling as the app's screens do, read an
/// interval step's target and what is left of it, the workout's time in each
/// α1 band so far, a quick reading's heart rate and streamed beats, and the
/// night's beat consistency with the screen's own caveat.
@MainActor
final class FloAppReachTests: XCTestCase {
    private struct World {
        let router: CompactToolRouter
        let archive: SessionArchive
        let viewModel: AssistantViewModel
    }

    private func world() -> World {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FloAppReachTests-\(UUID().uuidString)", isDirectory: true)
        let archive = SessionArchive(directory: directory)
        let dependencies = AppDependencies()
        dependencies.overrides.sessionArchive = archive
        dependencies.overrides.settingsManager = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        dependencies.overrides.liveWorkoutBroker = LiveWorkoutBroker()
        let viewModel = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: directory.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: directory.appendingPathComponent("user_facts.json"))
        )
        dependencies.overrides.assistantViewModel = viewModel
        let scope = AppDependencies.install(dependencies)
        addTeardownBlock { @MainActor in
            scope.end()
            attempt("FloAppReachTests.cleanUp") { try FileManager.default.removeItem(at: directory) }
        }
        let registry = AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(dependencies))
        return World(router: CompactToolRouter(registry: registry), archive: archive, viewModel: viewModel)
    }

    private func night(endingDaysAgo days: Int) -> HRVSession {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(-days) * 86_400 - 2 * 3_600)
        let timeDomain = TimeDomainMetrics(meanRR: 1000, sdnn: 55, rmssd: 45, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: 12)
        let nonlinear = NonlinearMetrics(sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: 0.8, dfaAlpha1R2: 0.95)
        var session = HRVSession(startDate: start, tags: [], sessionType: .overnight)
        session.endDate = start.addingTimeInterval(8 * 3_600)
        session.state = .complete
        session.hrvDataQuality = .good
        session.recoveryScore = 7
        session.analysisResult = HRVAnalysisResult(
            windowStart: 0, windowEnd: 400, timeDomain: timeDomain,
            frequencyDomain: FrequencyDomainMetrics(vlf: 300, lf: 900, hf: 700, lfHfRatio: 1.3, totalPower: 1900),
            nonlinear: nonlinear, ansMetrics: nil, artifactPercentage: 1, cleanBeatCount: 400, analysisDate: start
        )
        return session
    }

    private func stored(_ archive: SessionArchive) throws -> HRVSession {
        let id = try XCTUnwrap(archive.store.entries.first?.sessionId)
        return try XCTUnwrap(archive.retrieve(id))
    }

    private func text(_ value: FactValue?) -> String? {
        guard case let .string(text)? = value else { return nil }
        return text
    }

    private func number(_ value: FactValue?) -> Double? {
        switch value {
        case let .integer(number)?: Double(number)
        case let .double(number)?: number
        default: nil
        }
    }

    private func status(_ value: FactValue) -> String? {
        guard case let .record(fields) = value, case let .string(text)? = fields["status"] else { return nil }
        return text
    }

    /// A session edit the user asks for and then confirms: the first call
    /// asks, the app shows the question under the reply, the user says yes,
    /// and the same call runs.
    @discardableResult
    private func confirmedEdit(_ world: World, _ argsJSON: String) async -> FactValue {
        let viewModel = world.viewModel
        viewModel.turns = [ChatTurn(role: .user, text: "edit last night"), ChatTurn(role: .assistant, text: "…")]
        let asked = await world.router.resolveTool(name: "session_edit", argsJSON: argsJSON)
        XCTAssertEqual(status(asked), "confirmation_required", "edited without asking: \(asked)")
        viewModel.actionConfirmations.showPending(in: &viewModel.turns, spokenReply: false)
        viewModel.turns += [ChatTurn(role: .user, text: "yes"), ChatTurn(role: .assistant, text: "…")]
        return await world.router.resolveTool(name: "session_edit", argsJSON: argsJSON)
    }

    // MARK: - Editing a session

    func testSessionEditTagsANightAndTakesTheTagOffAgain() async throws {
        let world = world()
        _ = try world.archive.archive(night(endingDaysAgo: 0), skipSameNightMerge: true)
        let tag = try XCTUnwrap(ReadingTag.systemTags.first)
        await confirmedEdit(world, #"{"do":"add_tag","tag":"\#(tag.displayName)"}"#)
        XCTAssertTrue(try stored(world.archive).tags.contains { $0.id == tag.id })
        await confirmedEdit(world, #"{"do":"remove_tag","tag":"\#(tag.displayName.uppercased())"}"#)
        XCTAssertFalse(try stored(world.archive).tags.contains { $0.id == tag.id })
    }

    /// A workout edit picks its workout as every workout lookup does: a day
    /// with a run and then a walk edits the run when the selector names it.
    func testSessionEditPicksTheWorkoutTheSelectorNames() async throws {
        let world = world()
        let day = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86_400)
        for (sport, hour) in [(Sport.run, 8.0), (Sport.walk, 17.0)] {
            var workout = HRVSession(startDate: day.addingTimeInterval(hour * 3_600), tags: [], sessionType: .workout)
            workout.endDate = workout.startDate.addingTimeInterval(1_800)
            workout.state = .complete
            workout.workoutMetadata = WorkoutMetadata(sport: sport)
            _ = try world.archive.archive(workout, skipSameNightMerge: true)
        }
        let iso = FactLocalDay.formatter().string(from: day)
        await confirmedEdit(world, #"{"do":"set_note","which":"workout","date":"\#(iso),run","note":"hill repeats"}"#)
        let sessions = try world.archive.store.entries.compactMap { try world.archive.retrieve($0.sessionId) }
        XCTAssertEqual(sessions.first { $0.workoutMetadata?.sport == .run }?.notes, "hill repeats")
        XCTAssertNil(sessions.first { $0.workoutMetadata?.sport == .walk }?.notes)
    }

    func testSessionEditAsksBeforeReplacingANote() async throws {
        let world = world()
        _ = try world.archive.archive(night(endingDaysAgo: 0), skipSameNightMerge: true)
        await confirmedEdit(world, #"{"do":"set_note","note":"slept at my parents'"}"#)
        XCTAssertEqual(try stored(world.archive).notes, "slept at my parents'")
        world.viewModel.turns = [ChatTurn(role: .user, text: "note that I had a late dinner")]
        let asked = await world.router.resolveTool(name: "session_edit", argsJSON: #"{"do":"set_note","note":"late dinner"}"#)
        XCTAssertEqual(status(asked), "confirmation_required", "replaced a note unasked: \(asked)")
        XCTAssertEqual(try stored(world.archive).notes, "slept at my parents'")
    }

    func testSessionEditSetsTheMorningFeelingWithItsReasons() async throws {
        let world = world()
        _ = try world.archive.archive(night(endingDaysAgo: 0), skipSameNightMerge: true)
        await confirmedEdit(world, #"{"do":"set_feeling","feeling":"2","feeling_tags":"sore, Tired, nonsense"}"#)
        let session = try stored(world.archive)
        XCTAssertEqual(session.morningFeeling, 2)
        XCTAssertEqual(session.morningFeelingTags, [.sore, .tired])
        let refused = await world.router.resolveTool(name: "session_edit", argsJSON: #"{"do":"set_feeling","feeling":"9"}"#)
        guard case .missing(.invalidParameter, _) = refused else { return XCTFail("a feeling of 9 was taken: \(refused)") }
    }

    // MARK: - Live reads

    func testAnIntervalStepCarriesItsTargetAndTheDistanceLeft() throws {
        let controller = IntervalController()
        let step = IntervalStep(index: 0, durationSec: nil, distanceMeters: 1_000, target: .hrRange(lo: 150, hi: 160), label: "interval")
        controller.load(plan: IntervalPlan(id: UUID(), name: "1 km", steps: [step], repeatCount: 1))
        controller.tick(totalDistanceMeters: 2_000)
        controller.tick(totalDistanceMeters: 2_300)
        let snapshot = try XCTUnwrap(controller.liveProgressSnapshot())
        XCTAssertEqual(snapshot.stepRemainingMeters, 700)
        XCTAssertNil(snapshot.stepRemainingSec)
        let fields = WorkoutLiveNamespace.intervalStepExtras(snapshot)
        XCTAssertEqual(text(fields["target_kind"]), "hr_range")
        XCTAssertEqual(number(fields["target_low_bpm"]), 150)
        XCTAssertEqual(number(fields["target_high_bpm"]), 160)
        XCTAssertEqual(number(fields["step_distance_remaining_m"]), 700)
    }

    func testTheWorkoutsTimeInEachAlpha1BandSoFar() throws {
        XCTAssertTrue(WorkoutLiveNamespace.alpha1BandFields([]).isEmpty)
        let samples = (0 ..< 900).map { second in
            WorkoutSample(
                offsetSec: second, heartRate: 140, distanceMeters: Double(second) * 3, paceSecPerKm: 333, cadenceStepsPerMin: 160,
                altitudeMeters: 10, alpha1: second < 600 ? 1.0 : 0.6, mets: nil, powerWatts: nil
            )
        }
        guard case let .record(bands)? = WorkoutLiveNamespace.alpha1BandFields(samples)["alpha1_band_seconds_so_far"],
              case let .integer(easy)? = bands["seconds_easy"], case let .integer(moderate)? = bands["seconds_moderate_hard"] else {
            return XCTFail("no band record")
        }
        XCTAssertGreaterThan(easy, 0)
        XCTAssertGreaterThan(moderate, 0)
        XCTAssertLessThanOrEqual(easy + moderate, 900)
    }

    func testAQuickReadingCountsStreamedBeatsAndCarriesTheHeartRate() {
        let now = Date()
        let mirror = LiveHRVMirror.Snapshot(
            phaseLabel: "streaming", phaseDescription: "Quick streaming", isCollecting: true, beatCount: 0, sessionStartAt: now.addingTimeInterval(-90), lastErrorDescription: nil
        )
        let strap = LiveHRVMirror.StrapLive(heartRate: 62, heartRateAt: now.addingTimeInterval(-2), streamedBeats: 88)
        let live = CollectorBindings.liveSnapshot(from: mirror, strap: strap, now: now)
        XCTAssertEqual(live.beatCount, 88)
        XCTAssertEqual(live.heartRate, 62)
        let finished = LiveHRVMirror.Snapshot(
            phaseLabel: "analyzing", phaseDescription: "Analyzing", isCollecting: false, beatCount: 95, sessionStartAt: nil, lastErrorDescription: nil
        )
        XCTAssertEqual(CollectorBindings.liveSnapshot(from: finished, strap: strap, now: now).beatCount, 95)
    }

    // MARK: - Beat consistency

    func testBeatConsistencyAlwaysCarriesTheScreensCaveat() {
        let features = BeatConsistency.Features(pNN50: 0.1, cvRR: 0.05, ratio: 1)
        let calibrating = BeatConsistency.NightlyResult(
            score: nil, band: nil, state: .calibrating(nightsCollected: 5, nightsNeeded: 14), nightlyFeatureMedians: features, fracHigh: features, scoringWindowCount: 700
        )
        let scored = BeatConsistency.NightlyResult(
            score: 82, band: .consistent, state: .normal, nightlyFeatureMedians: features, fracHigh: features, scoringWindowCount: 700
        )
        for result in [calibrating, scored] {
            guard case let .record(record) = BeatConsistencyNamespace.beatConsistencyRecord(result, night: Date()),
                  case let .string(caveat)? = record["caveat"] else { return XCTFail("no caveat") }
            XCTAssertTrue(caveat.contains("700"), caveat)
            XCTAssertFalse(caveat.lowercased().contains("diagnos"), caveat)
            XCTAssertEqual(record["score"].map { _ in true }, result.score.map { _ in true })
        }
        guard case let .record(record) = BeatConsistencyNamespace.beatConsistencyRecord(calibrating, night: Date()) else { return XCTFail("no record") }
        XCTAssertEqual(text(record["state"]), "calibrating")
        XCTAssertEqual(number(record["nights_needed"]), 14)
    }

    /// A reader of the earlier nights' features is resumed by the warm-up
    /// itself: nights without a beat stream yield no features, so only the
    /// walk's end can release it, and it returns then rather than at the
    /// wait's deadline.
    ///
    /// The check is that the deadline did not release the reader, not that
    /// the walk was quick. The deadline is a sleep of
    /// `BeatConsistencyPriorsWait.maxWaitSec` that starts after `startedAt`,
    /// so a return any sooner than that is one the deadline cannot have
    /// made. How long the walk itself takes depends on the runner's load: it
    /// decodes each night at `.utility` under the archive's lock.
    func testPriorsReturnWhenTheWarmUpEnds() async throws {
        let world = world()
        for days in 1 ... 3 {
            _ = try world.archive.archive(night(endingDaysAgo: days), skipSameNightMerge: true)
        }
        let ids = world.archive.store.entries.map(\.sessionId)
        XCTAssertEqual(ids.count, 3, "the premise: three nights archived")
        let cache = AppDependencies().analysis.beatConsistencyPriorsCache
        addTeardownBlock { @MainActor in
            for id in ids { cache.invalidate(id) }
        }
        let startedAt = Date()
        let priors = await cache.priors(for: ids, archive: world.archive)
        XCTAssertTrue(priors.isEmpty, "nights without a beat stream feed no baseline")
        XCTAssertFalse(cache.isWarming, "the reader waited for the walk to end")
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), BeatConsistencyPriorsWait.maxWaitSec, "the walk's end resumed the reader, not its deadline")
    }

    // MARK: - Every new read is reachable

    func testTheNewReadsAreCallable() async {
        let world = world()
        let calls: [(String, String)] = [
            ("get_hrv", #"{"which":"beat_consistency"}"#),
            ("get_app_state", #"{"aspect":"sync"}"#),
            ("get_app_state", #"{"aspect":"weather"}"#),
            ("get_app_state", #"{"aspect":"strap_recording"}"#),
            ("get_workout", #"{"which":"alpha1_crossings","date":"2026-01-05"}"#),
            ("get_training_load", #"{"which":"aerobic_threshold_trend","period":"last_90d"}"#),
            ("app_task", #"{"do":"list_health_imports"}"#)
        ]
        for (tool, args) in calls {
            let value = await world.router.resolveTool(name: tool, argsJSON: args)
            if case let .missing(reason, detail) = value {
                XCTAssertNotEqual(reason, .invalidParameter, "\(tool) \(args): \(detail ?? "")")
                XCTAssertFalse(detail?.hasPrefix("no such key") == true, "\(tool) \(args) points at a key that doesn't exist")
            }
        }
    }
}
