@testable import Emuqu
import XCTest

/// A provider whose terms let it train on what it receives (DeepSeek, Gemini)
/// is given nothing Apple Health or the iPhone's motion sensor supplied: not
/// through a tool, a context render, a correction, history or a summary
/// (`HealthDataSharing`). A provider that does not train on it still gets it.
@MainActor
final class AppleHealthSharingTests: XCTestCase {
    // Sentinel values that appear nowhere but in what Apple Health or the
    // motion sensor supplied.
    private static let spo2 = 93.71
    private static let respiratoryRate = 17.93
    private static let wristTemperature = 0.371
    private static let cadence = 171.37
    private static let importedWalkNote = "sentinel-apple-health-walk"
    private static let importedWalkMeters = 4_321.5
    /// Each sentinel as a tool result or a render may write it.
    private static let sentinels = ["93.71", "93.7", "17.93", "17.9", "0.371", "171.37", "171.4", importedWalkNote, "4321"]

    // MARK: - Provider terms

    func testEveryProviderStatesItsDataUse() {
        let training = ProviderID.allCases.filter { $0.dataUse == .mayTrainModels }
        XCTAssertEqual(Set(training), [.gemini, .deepseek])
        for provider in ProviderID.allCases {
            XCTAssertEqual(HealthDataSharing.forProvider(provider).withholdsAppleHealth, training.contains(provider), provider.rawValue)
        }
    }

    // MARK: - History, summary and corrections

    func testAReplyWrittenWithAppleHealthNeverReachesATrainingProvider() {
        var reply = ChatTurn(role: .assistant, text: "You slept 6 h 43 min.", providerID: .anthropic)
        reply.sensitivity = HealthDataSharing.allData.replyMark
        let turns = [ChatTurn(role: .user, text: "How did I sleep?"), reply, ChatTurn(role: .user, text: "And today?")]
        for provider in ProviderID.allCases {
            let kept = AssistantViewModel.truncateForSend(turns, provider: provider).kept
            XCTAssertEqual(kept.contains { $0.text == reply.text }, provider.dataUse == .notUsedForTraining, provider.rawValue)
        }
        XCTAssertNil(HealthDataSharing.withoutAppleHealth.replyMark, "a reply written without Apple Health may go to every provider")
    }

    func testTheStrictestMarkWins() {
        XCTAssertEqual(TurnSensitivity.strictest(.appleHealth, .ambientLocation), .ambientLocation)
        XCTAssertEqual(TurnSensitivity.strictest(nil, .appleHealth), .appleHealth)
        XCTAssertNil(TurnSensitivity.strictest(nil, nil))
    }

    /// Replies saved before the mark existed were all written with Apple
    /// Health in front of the model; a reply this build saves keeps its own.
    func testAReplySavedBeforeTheMarkReadsAsAppleHealth() throws {
        let legacy = Data("""
        {"id":"\(UUID().uuidString)","role":"assistant","text":"hi","createdAt":\(Date().timeIntervalSinceReferenceDate)}
        """.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ChatTurn.self, from: legacy).sensitivity, .appleHealth)
        let fresh = ChatTurn(role: .assistant, text: "hi", providerID: .deepseek)
        XCTAssertNil(try JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(fresh)).sensitivity)
    }

    func testASummaryOfAppleHealthRepliesIsWithheldFromATrainingProvider() {
        let summary = ConversationSummary(text: "Short sleep all week.", sensitivity: .appleHealth)
        XCTAssertNil(summary.text(for: .deepseek))
        XCTAssertNil(summary.text(for: .gemini))
        XCTAssertEqual(summary.text(for: .anthropic), summary.text)
    }

    func testAnAppleHealthCorrectionIsLeftOutOfATrainingProvidersPrompt() {
        MetricsVerifier.clearCorrections()
        defer { MetricsVerifier.clearCorrections() }
        let text = "You slept 9 hours."
        let range = text.range(of: "9 hours") ?? text.startIndex ..< text.endIndex
        MetricsVerifier.recordCorrections([MetricsVerifier.Discrepancy(
            metric: "sleep_duration", claimed: "9 hours", actual: "6 hours and 43 minutes", absoluteDelta: 137, range: range, sensitivity: .appleHealth
        )])
        XCTAssertNil(MetricsVerifier.pendingCorrectionsBlock(for: .deepseek))
        XCTAssertTrue(MetricsVerifier.pendingCorrectionsBlock(for: .anthropic)?.contains("6 hours and 43 minutes") == true)
    }

    // MARK: - Memory, notes and summaries written with Apple Health

    /// A fact kept from a reply written with Apple Health data, or saved by
    /// the model on such a turn, stays out of a training provider's prompt;
    /// what the user typed goes to every provider.
    func testAMarkedFactStaysOutOfATrainingProvidersPrompt() throws {
        let store = UserFactsStore(fileURL: try temporaryFile("facts.json"))
        store.add("Training for a marathon", origin: .user, sensitivity: nil)
        store.add("Sleeps about 6.5 h, SpO2 in the low 90s", origin: .user, sensitivity: HealthDataSharing.allData.replyMark)
        for provider in [ProviderID.deepseek, .gemini] {
            let block = store.systemPromptBlock(for: provider)
            XCTAssertTrue(block.contains("Training for a marathon"), provider.rawValue)
            XCTAssertFalse(block.contains("SpO2"), "\(provider.rawValue) was given a fact written with Apple Health")
        }
        XCTAssertTrue(store.systemPromptBlock(for: .anthropic).contains("SpO2"))
    }

    /// A kept suggestion keeps the mark of the reply it was taken from.
    func testAKeptSuggestionKeepsTheMarkOfItsReply() throws {
        let store = UserFactsStore(fileURL: try temporaryFile("facts.json"))
        store.suggest("Slept badly all week", sensitivity: .appleHealth)
        let suggestion = try XCTUnwrap(store.suggestions.first)
        XCTAssertNotEqual(store.acceptSuggestion(suggestion.id), .notSaved)
        XCTAssertEqual(store.facts.first?.sensitivity, .appleHealth)
        XCTAssertEqual(store.facts.first?.origin, .user)
        XCTAssertEqual(store.systemPromptBlock(for: .deepseek), "")
    }

    /// A fact saved before facts were marked reads as written with Apple
    /// Health whatever its origin: earlier builds saved a reply's text as the
    /// user's own. A fact this build saves keeps its own mark.
    func testAFactSavedBeforeTheMarkReadsAsAppleHealth() throws {
        func decoded(_ origin: String?) throws -> UserFactsStore.Fact {
            let originField = origin.map { #","origin":"\#($0)""# } ?? ""
            let json = #"{"id":"\#(UUID().uuidString)","text":"t","createdAt":"2026-01-01T00:00:00Z"\#(originField)}"#
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(UserFactsStore.Fact.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try decoded("user").sensitivity, .appleHealth)
        XCTAssertFalse(try decoded("user").maySend(to: .deepseek))
        XCTAssertTrue(try decoded("user").maySend(to: .anthropic))
        XCTAssertEqual(try decoded("inferred").sensitivity, .appleHealth)
        XCTAssertEqual(try decoded(nil).sensitivity, .appleHealth)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let fresh = UserFactsStore.Fact(text: "t", origin: .inferred, sensitivity: nil)
        XCTAssertNil(try decoder.decode(UserFactsStore.Fact.self, from: encoder.encode(fresh)).sensitivity)
    }

    /// The memory and artifact read tools leave out, for a training provider,
    /// a fact or note the model wrote with Apple Health in front of it; a
    /// provider given Apple Health reads both.
    func testTheMemoryAndNoteToolsLeaveOutMarkedEntriesForATrainingProvider() async throws {
        let dependencies = AppDependencies()
        let facts = UserFactsStore(fileURL: try temporaryFile("facts.json"))
        let artifacts = AssistantArtifactStore(directory: try temporaryFile("artifacts"))
        facts.add("Marked fact 6 h 43 min", origin: .user, sensitivity: .appleHealth)
        facts.add("Plain fact marathon", origin: .user, sensitivity: nil)
        artifacts.add(kind: .note, body: "Marked note SpO2 93", sensitivity: .appleHealth)
        artifacts.add(kind: .note, body: "Plain note groceries", sensitivity: nil)
        dependencies.overrides.userFactsStore = facts
        dependencies.overrides.assistantArtifactStore = artifacts
        for sharing in [HealthDataSharing.withoutAppleHealth, .allData] {
            let registry = AppFactResolverFactory.build(
                archive: try makeArchive(), settings: { UserSettings() }, services: FactServices(dependencies, sharing: sharing)
            )
            let memory = await registry.resolveAsync("assistant.memory.list").toolResultJSON(asOf: Date())
            let notes = await registry.resolveAsync("assistant.artifacts.list_all").toolResultJSON(asOf: Date())
            XCTAssertTrue(memory.contains("Plain fact") && notes.contains("Plain note"))
            XCTAssertEqual(memory.contains("Marked fact"), !sharing.withholdsAppleHealth, "memory under \(sharing)")
            XCTAssertEqual(notes.contains("Marked note"), !sharing.withholdsAppleHealth, "notes under \(sharing)")
        }
    }

    /// An artifact saved before artifacts were marked reads as written with
    /// Apple Health; one this build saves keeps its own mark.
    func testAnArtifactSavedBeforeTheMarkReadsAsAppleHealth() throws {
        let json = #"{"id":"\#(UUID().uuidString)","kind":"note","status":"open","body":"b","createdAt":0,"updatedAt":0}"#
        XCTAssertEqual(try JSONDecoder().decode(AssistantArtifactStore.Artifact.self, from: Data(json.utf8)).sensitivity, .appleHealth)
        let fresh = AssistantArtifactStore.Artifact(kind: .note, body: "b", sensitivity: nil)
        XCTAssertNil(try JSONDecoder().decode(AssistantArtifactStore.Artifact.self, from: JSONEncoder().encode(fresh)).sensitivity)
    }

    /// An artifact file written before the mark loads, and its notes stay
    /// out of a training provider's reads while every note stays listed.
    func testANoteSavedBeforeTheMarkStaysOutOfATrainingProvidersReads() async throws {
        let directory = try temporaryFile("artifacts")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = #"[{"id":"\#(UUID().uuidString)","kind":"note","status":"open","body":"Legacy note SpO2 93","createdAt":0,"updatedAt":0}]"#
        try Data(legacy.utf8).write(to: directory.appendingPathComponent("artifacts.json"))
        let artifacts = AssistantArtifactStore(directory: directory)
        XCTAssertEqual(artifacts.list(includeResolved: true).map(\.body), ["Legacy note SpO2 93"])
        let dependencies = AppDependencies()
        dependencies.overrides.assistantArtifactStore = artifacts
        let registry = AppFactResolverFactory.build(
            archive: try makeArchive(), settings: { UserSettings() }, services: FactServices(dependencies, sharing: .withoutAppleHealth)
        )
        let notes = await registry.resolveAsync("assistant.artifacts.list_all").toolResultJSON(asOf: Date())
        XCTAssertFalse(notes.contains("Legacy note"))
    }

    /// A note changed on a turn with Apple Health keeps the stricter mark.
    func testAChangedNoteKeepsTheStricterMark() throws {
        let store = AssistantArtifactStore(directory: try temporaryFile("artifacts"))
        let note = store.add(kind: .note, body: "Groceries", sensitivity: .appleHealth)
        XCTAssertEqual(store.updateBody(id: note.id, body: "Groceries\n- milk", sensitivity: nil)?.sensitivity, .appleHealth)
    }

    /// Each sharing keeps its own summary and its own place in the history:
    /// a training provider is given the summary of the turns it may see, and
    /// a summary written by another provider does not stall it.
    func testEachSharingKeepsItsOwnSummary() throws {
        let model = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: try temporaryFile("chat.json")),
            factsStore: UserFactsStore(fileURL: try temporaryFile("facts.json"))
        )
        model.priorSummaries = ConversationSummaries([
            .allData: ConversationSummary(text: "Slept 5 h all week.", sensitivity: .appleHealth),
            .withoutAppleHealth: ConversationSummary(text: "Training for a marathon.", sensitivity: nil)
        ])
        XCTAssertEqual(model.summaryText(for: .deepseek), "Training for a marathon.")
        XCTAssertEqual(model.summaryText(for: .anthropic), "Slept 5 h all week.")
        let dropped = [ChatTurn(role: .user, text: "a"), ChatTurn(role: .assistant, text: "b"), ChatTurn(role: .user, text: "c")]
        model.summarizedThroughTurnIDs[.allData] = dropped[1].id
        XCTAssertEqual(model.unsummarizedTurns(in: dropped, for: .anthropic).map(\.text), ["c"])
        XCTAssertEqual(model.unsummarizedTurns(in: dropped, for: .deepseek).map(\.text), ["a", "b", "c"])
    }

    // MARK: - Live heart-rate figures and the past

    /// A max heart rate set by formula from a birthday Apple Health filled in
    /// would give a training provider the age; its live copy, and the coach's
    /// fact sheet, carry the max, zones and threshold from the settings it
    /// sees.
    func testTheLiveMaxHeartRateCarriesNoAgeFromAppleHealth() throws {
        var settings = UserSettings()
        settings.birthday = Calendar.current.date(byAdding: .year, value: -61, to: Date())
        settings.profileFieldsFromHealth.insert(.birthday)
        let fromHealth = settings.effectiveMaxHR
        let profile = LiveHeartRateProfile.withoutAppleHealth(settings: settings, rows: [])
        XCTAssertNotEqual(profile.userMaxHR, fromHealth, "the max still holds the Apple Health age")
        XCTAssertEqual(profile.userMaxHR, UserSettings().effectiveMaxHR)
        var live = makeLive()
        live.userMaxHR = fromHealth
        live.thresholdHeartRate = settings.effectiveLTHR
        let shaped = live.withoutAppleHealthReadings(profile: profile)
        XCTAssertEqual(shaped.userMaxHR, profile.userMaxHR)
        XCTAssertEqual(shaped.thresholdHeartRate, profile.thresholdHeartRate)
    }

    /// The zones a training provider is given are binned from the rows it
    /// may see, without the wrist heart rate.
    func testTheLiveZonesLeaveOutTheWristHeartRate() {
        let rows = (0 ..< 60).map { WorkoutSample(offsetSec: $0, heartRate: 170) }
        let samples = LiveWorkoutSamples(rows: rows, wristHROffsets: Set(0 ..< 60))
        let profile = LiveHeartRateProfile.withoutAppleHealth(settings: UserSettings(), rows: samples.withoutAppleHealthReadings())
        XCTAssertEqual(profile.zones.totalSec, 0, "seconds of wrist heart rate were binned")
    }

    /// The sport averages and race predictions in a training provider's live
    /// copy are the ones computed without Apple Health, or none.
    func testTheLivePastFiguresAreTheOnesComputedWithoutAppleHealth() {
        var live = makeLive()
        live.historicalSportAvgHR = 151
        live.predictedRaceTime5KSec = 1_500
        let profile = LiveHeartRateProfile.withoutAppleHealth(settings: UserSettings(), rows: [])
        let unshaped = live.withoutAppleHealthReadings(profile: profile)
        XCTAssertNil(unshaped.historicalSportAvgHR)
        XCTAssertNil(unshaped.predictedRaceTime5KSec)
        let baselines = WorkoutHistoryBaselines(sport: .run, avgPaceSecPerKm: 330, avgHR: 144, avgAlpha1: nil, sampleCount: 3)
        live.historyWithoutAppleHealth = LiveHistoryFigures(baselines: baselines, racePredictionsByDistance: [5_000: 1_620], climbAhead: nil, visitsHere: nil)
        let shaped = live.withoutAppleHealthReadings(profile: profile)
        XCTAssertEqual(shaped.historicalSportAvgHR, 144)
        XCTAssertEqual(shaped.predictedRaceTime5KSec, 1_620)
    }

    /// The sport averages a workout starts with for a training provider are
    /// computed from the past workouts it may see: a workout Apple Health
    /// supplied counts only in the whole-data figures.
    func testTheStartHistoryLeavesOutAWorkoutAppleHealthSupplied() throws {
        let (walk, run) = (makeImportedWalk(), makeStrapRun())
        let sport = try XCTUnwrap(walk.workoutMetadata?.sport)
        XCTAssertEqual(run.workoutMetadata?.sport, sport)
        let figures = WorkoutSessionLifecycle.historyFigures(from: [walk, run], sport: sport)
        XCTAssertEqual(figures.baselines.sampleCount, 2)
        XCTAssertEqual(figures.baselinesWithoutAppleHealth.sampleCount, 1, "the Apple Health workout reached a training provider's averages")
    }

    /// A correction of a heart rate the strap measured holds no Apple Health
    /// data; one that may be the Apple Watch's does.
    func testAStrapHeartRateCorrectionIsNotMarked() {
        var live = makeLive()
        live.heartRateFromWatch = false
        XCTAssertNil(MetricsVerifier.verify("Your HR is 180 bpm.", againstLive: live).first?.sensitivity)
        live.heartRateFromWatch = true
        XCTAssertEqual(MetricsVerifier.verify("Your HR is 180 bpm.", againstLive: live).first?.sensitivity, .appleHealth)
    }

    // MARK: - A past night's age

    /// A past night's text is written with the age the user had that night,
    /// not today's.
    func testAPastNightIsWrittenWithThatNightsAge() throws {
        var settings = UserSettings()
        let calendar = Calendar.current
        settings.birthday = try XCTUnwrap(calendar.date(byAdding: .day, value: -10, to: calendar.date(byAdding: .year, value: -40, to: Date()) ?? Date()))
        var night = HRVSession(startDate: try XCTUnwrap(calendar.date(byAdding: .day, value: -30, to: Date())), sessionType: .overnight)
        night.endDate = night.startDate.addingTimeInterval(8 * 3_600)
        for sharing in [HealthDataSharing.allData, .withoutAppleHealth] {
            XCTAssertEqual(sharing.nightSettings(of: night, settings: settings).userAge, 39, "\(sharing)")
        }
        XCTAssertEqual(settings.age, 40)
    }

    /// The archive's source ledger reads each session once, and reads again
    /// only a session it was told to forget.
    func testTheSourceLedgerReadsASessionOnce() {
        let ledger = HealthKitSourceLedger()
        let id = UUID()
        var reads = 0
        let read: () -> Bool? = {
            reads += 1
            return false
        }
        XCTAssertFalse(ledger.isSuppliedByAppleHealth(id, read: read))
        XCTAssertFalse(ledger.isSuppliedByAppleHealth(id, read: read))
        XCTAssertEqual(reads, 1)
        ledger.forgetAll(except: [id])
        _ = ledger.isSuppliedByAppleHealth(id, read: read)
        XCTAssertEqual(reads, 1, "a session still in the archive was read again")
        ledger.forgetAll(except: [])
        _ = ledger.isSuppliedByAppleHealth(id, read: read)
        XCTAssertEqual(reads, 2)
    }

    // MARK: - Shaping

    /// iCloud and a training provider leave out the same readings: the
    /// upload is that shaping with the auto window dropped and, for a
    /// workout, the figures worked out from the profile left out.
    func testTheReadingsLeftOutAreWhatUploadableSendsBeforeTheAutoWindow() throws {
        let night = makeNight()
        var expected = CloudSessionPayload.uploadable(night)
        expected.autoWindowResult = night.autoWindowResult
        expected.autoWindowScore = night.autoWindowScore
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(
            try encoder.encode(CloudSessionPayload.withoutAppleHealthOrMotionReadings(night)), try encoder.encode(expected),
            "the iCloud rule and the AI rule drifted apart"
        )
        var run = makeStrapRun()
        run.workoutMetadata?.maxHeartRateFromAppleHealth = false
        run.workoutMetadata?.bodyWeightFromAppleHealth = false
        XCTAssertEqual(
            try encoder.encode(CloudSessionPayload.withoutAppleHealthOrMotionReadings(run)),
            try encoder.encode(CloudSessionPayload.uploadable(run))
        )
    }

    func testATrainingProviderNeverSeesASessionAppleHealthSupplied() {
        XCTAssertNil(HealthDataShaping.session(makeImportedWalk(), sharing: .withoutAppleHealth))
        XCTAssertNotNil(HealthDataShaping.session(makeImportedWalk(), sharing: .allData))
    }

    func testTheLiveWorkoutKeepsOnlyWhatTheStrapMeasured() {
        var live = makeLive()
        live.heartRateFromWatch = true
        live.peakHRFromWatch = false
        let shaped = live.withoutAppleHealthReadings(profile: .withoutAppleHealth(settings: UserSettings(), rows: []))
        XCTAssertNil(shaped.heartRate, "the wrist heart rate was kept")
        XCTAssertEqual(shaped.peakHR, live.peakHR, "the strap's peak was dropped")
        XCTAssertEqual(shaped.stepCount, 0)
        XCTAssertNil(shaped.cadenceStepsPerMin)
    }

    /// Editing a session for a training provider writes the stored session,
    /// never the shaped copy that provider reads: its Apple Health snapshots
    /// stay on this device.
    func testAnEditForATrainingProviderKeepsTheStoredAppleHealthReadings() throws {
        let archive = try makeArchive()
        let night = try XCTUnwrap(archive.store.entries.first { $0.sessionType == .overnight })
        try FactArchive(archive, sharing: .withoutAppleHealth).updateStoredSession(night.sessionId) { $0.notes = "late dinner" }
        let stored = try XCTUnwrap(archive.retrieveOrLog(night.sessionId))
        XCTAssertEqual(stored.notes, "late dinner")
        XCTAssertEqual(stored.vitalsSnapshot?.oxygenSaturation, Self.spo2)
        XCTAssertNotNil(stored.sleepSnapshot)
    }

    // MARK: - Every read tool

    /// The class test: every health read tool, with each option its
    /// description lists, and `lookup_fact` on every health key, answers a
    /// training provider without one value Apple Health or the motion sensor
    /// supplied.
    func testNoReadToolGivesATrainingProviderAnAppleHealthValue() async throws {
        let router = try CompactToolRouter(registry: makeRegistry(sharing: .withoutAppleHealth))
        for (name, args) in Self.readCalls(keys: router.registry) {
            let json = await router.resolveTool(name: name, argsJSON: args).toolResultJSON(asOf: Date())
            for sentinel in Self.sentinels {
                XCTAssertFalse(json.contains(sentinel), "\(name) \(args) gave a training provider \(sentinel): \(json.prefix(300))")
            }
        }
    }

    func testAProviderThatDoesNotTrainStillSeesAppleHealth() async throws {
        let router = try CompactToolRouter(registry: makeRegistry(sharing: .allData))
        let workouts = await router.resolveTool(name: "list_workouts", argsJSON: #"{"which":"list","period":"30d"}"#).toolResultJSON(asOf: Date())
        XCTAssertTrue(workouts.contains(Self.importedWalkNote) || workouts.contains("4321"), "the imported walk was withheld from a provider given Apple Health")
    }

    func testAppleHealthKeysAnswerNotSharedForATrainingProvider() async throws {
        let registry = try makeRegistry(sharing: .withoutAppleHealth)
        for key in ["sleep.latest", "vitals.latest", "vitals.hr_now", "app.healthkit.today_activity"] {
            guard case let .missing(reason, _) = await registry.resolveAsync(key) else { return XCTFail("\(key) answered a training provider") }
            XCTAssertEqual(reason, .notSharedWithProvider, key)
        }
    }

    // MARK: - Context renders

    func testTheContextRendersHoldNoAppleHealthValueForATrainingProvider() async throws {
        let dependencies = AppDependencies()
        dependencies.overrides.sessionArchive = try makeArchive()
        let source = AssistantContextSource(services: ContextServices(dependencies))
        let withheld = await source.currentContext(sharing: .withoutAppleHealth)
        let whole = await source.currentContext(sharing: .allData)
        for render in [withheld.compactRender(includeAmbientLocation: false), withheld.renderLiveStateForCloud()] {
            for sentinel in Self.sentinels {
                XCTAssertFalse(render.contains(sentinel), "a training provider's context holds \(sentinel)")
            }
        }
        XCTAssertNotEqual(whole.compactRender(includeAmbientLocation: false), withheld.compactRender(includeAmbientLocation: false))
    }

    // MARK: - Fixtures

    /// The read tools that answer from the user's health data, each called
    /// bare and with every quoted option its main argument lists, then
    /// `lookup_fact` on every health key the registry holds.
    private static func readCalls(keys registry: FactResolverRegistry) -> [(String, String)] {
        let excluded: Set<String> = ["get_breadcrumbs", "get_routes", "get_app_state", "get_assistant_state", "find_data", "lookup_fact", "web_search"]
        let tools = CompactToolRouter.readTools().filter { !excluded.contains($0.name) && !$0.name.contains("location") }
        let toolCalls = tools.flatMap { spec in [(spec.name, "{}")] + options(of: spec).map { (spec.name, #"{"\#($0.key)":"\#($0.value)","period":"30d"}"#) } }
        let healthHeads = ["sleep", "vitals", "hrv", "recovery", "session", "workout", "walks", "user", "app.healthkit", "training", "baseline", "hrr", "tags", "stored", "score"]
        let keys = registry.namespaces.flatMap { $0.entries }.filter { entry in
            if case .action = entry { return false }
            return healthHeads.contains { entry.display.hasPrefix($0) }
        }
        return toolCalls + keys.map { ("lookup_fact", #"{"key":"\#($0.display)"}"#) }
    }

    /// Each `'quoted'` option in a tool's selector argument.
    private static func options(of spec: ToolSpec) -> [(key: String, value: String)] {
        let selectors = ["which", "field", "aspect", "metric"]
        return selectors.flatMap { selector -> [(key: String, value: String)] in
            guard let description = spec.inputSchema.properties[selector]?.description else { return [] }
            let quoted = description.matches(of: /'([a-z_0-9]+)'/).map { String($0.1) }
            return quoted.map { (selector, $0) }
        }
    }

    private func makeRegistry(sharing: HealthDataSharing) throws -> FactResolverRegistry {
        AppFactResolverFactory.build(
            archive: try makeArchive(), settings: { UserSettings() }, services: FactServices(.current, sharing: sharing)
        )
    }

    /// A path in a folder removed at teardown.
    private func temporaryFile(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AppleHealthSharing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary.
            }
        }
        return directory.appendingPathComponent(name)
    }

    private func makeArchive() throws -> SessionArchive {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AppleHealthSharing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: the folder is temporary.
            }
        }
        let archive = SessionArchive(directory: directory)
        for session in [makeNight(), makeImportedWalk(), makeStrapRun()] {
            _ = try archive.archive(session, skipSameNightMerge: true)
        }
        return archive
    }

    /// Last night, with sleep and vitals from Apple Health.
    private func makeNight() -> HRVSession {
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-3_600)
        var night = HRVSession(startDate: start, sessionType: .overnight)
        night.endDate = start.addingTimeInterval(7 * 3_600)
        night.state = .complete
        night.rrSeries = SnapshotFixtures.rrSeries()
        night.analysisResult = SnapshotFixtures.analysisResult()
        night.recoveryScore = 7.2
        night.sleepSnapshot = SleepData(
            date: start, totalSleepMinutes: 403, inBedMinutes: 440, deepSleepMinutes: 71, remSleepMinutes: 83,
            awakeMinutes: 19, sleepEfficiency: 92, boundarySource: .recordingBounds
        )
        night.vitalsSnapshot = RecoveryVitals(
            respiratoryRate: Self.respiratoryRate, respiratoryRateBaseline: 15, oxygenSaturation: Self.spo2, oxygenSaturationMin: 90,
            wristTemperature: Self.wristTemperature, wristTemperatureBaseline: 0, restingHeartRate: 52
        )
        night.autoWindowScore = 70
        return night
    }

    /// A walk imported whole from Apple Health.
    private func makeImportedWalk() -> HRVSession {
        var walk = SnapshotFixtures.workoutSession(start: Date().addingTimeInterval(-2 * 86_400))
        walk.notes = Self.importedWalkNote
        walk.workoutMetadata?.distanceMeters = Self.importedWalkMeters
        walk.deviceProvenance = DeviceProvenance(
            deviceId: "healthkit-import", deviceModel: "Apple Health", firmwareVersion: nil,
            recordingMode: .imported, appVersion: "1", osVersion: "1", capturedAt: Date()
        )
        return walk
    }

    /// A strap run whose per-second cadence came from the pedometer.
    private func makeStrapRun() -> HRVSession {
        var run = SnapshotFixtures.workoutSession(start: Date().addingTimeInterval(-3 * 86_400))
        run.workoutMetadata?.samples = SnapshotFixtures.workoutSamples().map { row in
            WorkoutSample(
                offsetSec: row.offsetSec, heartRate: row.heartRate, distanceMeters: row.distanceMeters, paceSecPerKm: row.paceSecPerKm,
                cadenceStepsPerMin: Self.cadence, altitudeMeters: row.altitudeMeters, alpha1: row.alpha1, mets: row.mets, powerWatts: row.powerWatts
            )
        }
        return run
    }

    private func makeLive() -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: 150, peakHR: 162, userMaxHR: 188,
            beatCount: 2_200, distanceMeters: 2_500, stepCount: 2_350, cadenceStepsPerMin: Self.cadence, elevationGainMeters: 18,
            alpha1: nil, alpha1Band: "Unknown", alpha1Status: "warmup", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 84, gpsAccuracyMeters: 5, currentPaceSecPerKm: 330, currentSpeedMS: 2.9, powerWatts: nil, currentMETs: nil,
            recentSplitPaces: [328, 331], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        )
    }
}
