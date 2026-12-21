@testable import Emuqu
import XCTest

/// A capability the model can't find doesn't exist for the user. Every
/// provider sees only the compact tools, so each catalog entry has to be
/// callable, or findable through `find_data` and readable through
/// `lookup_fact`. These fail when a new fact or action would be invisible.
@MainActor
final class FloDiscoverabilityTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FloDiscoverabilityTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that archived nothing leaves no directory to remove.
            }
        }
        return directory
    }

    private func makeRegistry() -> FactResolverRegistry {
        AppFactResolverFactory.build(
            archive: SessionArchive(directory: temporaryDirectory()), settings: { UserSettings() }, services: FactServices(.current)
        )
    }

    // MARK: - Nothing is unreachable

    /// An action outside the allow-list can't be called, and `lookup_fact`
    /// can't read an action, so it is dead to every model.
    func testEveryCatalogActionIsCallable() {
        let actions = makeRegistry().namespaces.flatMap(\.entries).filter(\.isAction).map(FactResolverRegistry.toolName(for:))
        XCTAssertFalse(actions.isEmpty)
        for action in actions {
            XCTAssertTrue(CompactToolRouter.allowedActionNames.contains(action), "\(action) is in the catalog but no model can call it")
        }
    }

    /// The tools that change something are the actions whose write policy
    /// declares a change for one of their operations: exactly the list the
    /// tool loop kept by hand before, so deriving it changed no tool's
    /// standing, and no read-only action became a change.
    func testWritePoliciesMarkTheToolsThatChangeSomething() {
        let handKept: Set<String> = [
            "routes_library_rename", "routes_library_save_workout", "routes_library_engage",
            "assistant_contacts_add", "assistant_contacts_remove", "assistant_email_compose",
            "assistant_memory_add", "assistant_memory_remove", "assistant_memory_clear", "assistant_memory_restore",
            "assistant_artifacts_add", "assistant_artifacts_update_status",
            "location_set_address", "directions_routeTo", "directions_clear",
            "workout_control", "session_edit", "app_task"
        ]
        let registry = makeRegistry()
        for name in CompactToolRouter.allowedActionNames {
            let writes = registry.actionWritePolicy(forToolName: name)?.operations.values.map(\.changesSomething) ?? []
            XCTAssertFalse(writes.isEmpty, "\(name) declares no write policy")
            XCTAssertEqual(writes.contains(true), handKept.contains(name), name)
        }
    }

    /// `find_data` searches every entry, not a hand-kept subset, so a fact
    /// added tomorrow is findable tomorrow.
    func testFindDataSearchesTheWholeCatalog() {
        let registry = makeRegistry()
        let entries = registry.namespaces.flatMap(\.entries)
        for entry in entries {
            let found = registry.entries(matching: entry.display, limit: entries.count).map(\.display)
            XCTAssertTrue(found.contains(entry.display), "\(entry.display) can't be found by its own key")
        }
    }

    /// A line in a description that ends in `\\` instead of `\` keeps a
    /// backslash and a line break in what every model reads.
    func testNoToolOrFactDescriptionCarriesABackslash() {
        let registry = makeRegistry()
        let tools = CompactToolRouter.schema(registry: registry).map { ($0.name, $0.description) }
        let facts = registry.namespaces.flatMap(\.entries).map { entry -> (String, String) in
            switch entry {
            case let .fixed(key, description, _, _, _): (key, description)
            case let .parameterized(pattern, _, description, _, _): (pattern, description)
            case let .composite(key, description, _, _, _, _): (key, description)
            case let .action(key, description, _, _, _, _): (key, description)
            }
        }
        for (name, description) in tools + facts {
            XCTAssertFalse(description.contains("\\"), "\(name)'s description carries a backslash")
        }
    }

    func testFindDataAndItsFallbackAreAlwaysOnTheToolList() {
        let names = CompactToolRouter.readTools().map(\.name)
        XCTAssertTrue(names.contains("find_data"))
        XCTAssertTrue(names.contains("lookup_fact"))
    }

    /// Cloud providers get every tool on every send: a schema past the
    /// retriever's target would be cut differently each turn, dropping tools
    /// and breaking the prompt cache.
    func testTheCloudSchemaIsNeverFiltered() {
        let schema = CompactToolRouter.schema(registry: makeRegistry())
        let sent = ToolRetriever.retrieve(query: "how did I sleep", tools: schema, catalogHash: "test")
        XCTAssertEqual(sent.map(\.name), schema.map(\.name))
    }

    /// Apple holds about a thousand tokens of tools, chosen per question.
    /// A question no typed tool names must still leave it a way to search.
    func testApplesTrimmedListKeepsAWayToTheAnswer() {
        let schema = CompactToolRouter.readTools().sorted { $0.name < $1.name }
        for query in ["ok thanks", "am I adapted to running in the heat", "what's my next turn", "is my heart rate recovering faster"] {
            let ranked = ToolRetriever.ranked(for: query, tools: schema)
            let kept = ToolRetriever.fitting(ranked, budget: 1024, cost: AppleToolCatalog.estimatedTokens(for:)).tools.map(\.name)
            XCTAssertTrue(kept.contains("find_data"), "'\(query)' leaves Apple no search: \(kept)")
        }
    }

    // MARK: - Real questions find the right thing

    /// What a runner actually asks, and the capability that answers it.
    func testRealQuestionsFindTheCapabilityThatAnswersThem() async {
        let router = CompactToolRouter(registry: makeRegistry())
        let cases: [(String, String)] = [
            ("heat acclimation", "heat.acclimation"),
            ("am I adapted to running in the heat", "heat.acclimation"),
            ("heart rate recovery trend", "hrr."),
            ("workout streak", "workout.streak"),
            ("next turn", "directions.next_step"),
            ("roads ahead", "location_roads_ahead"),
            ("grade adjusted pace", "workout.live.grade_adjusted_pace"),
            ("aerobic decoupling", "workout.live.aerobic_decoupling"),
            ("is it still recording", "hrv.live"),
            ("how am I doing on this hill vs last time", "segment"),
            ("beat consistency", "beat_consistency"),
            ("icloud sync", "app.sync"),
            ("aerobic threshold trend", "alpha1_threshold_trend"),
            ("recording waiting on the strap", "app.strap")
        ]
        for (query, expected) in cases {
            let value = await router.resolveTool(name: "find_data", argsJSON: #"{"query":"\#(query)"}"#)
            guard case let .list(rows) = value else { XCTFail("\(query): expected matches, got \(value)"); continue }
            XCTAssertLessThanOrEqual(rows.count, CompactToolRouter.findDataLimit)
            let names = rows.compactMap { row -> String? in
                guard case let .record(record) = row else { return nil }
                if case let .string(key) = record["lookup_fact_key"] { return key }
                if case let .string(tool) = record["call_tool"] { return tool }
                return nil
            }
            XCTAssertTrue(names.contains { $0.contains(expected) }, "'\(query)' did not find \(expected): \(names)")
        }
    }

    func testAKeyFindDataReturnsReadsThroughLookupFact() async throws {
        let router = CompactToolRouter(registry: makeRegistry())
        let value = await router.resolveTool(name: "find_data", argsJSON: #"{"query":"heat acclimation"}"#)
        guard case let .list(rows) = value else { return XCTFail("expected matches, got \(value)") }
        let key = try XCTUnwrap(rows.lazy.compactMap { row -> String? in
            guard case let .record(record) = row, case let .string(key) = record["lookup_fact_key"] else { return nil }
            return key
        }.first)
        let read = await router.resolveTool(name: "lookup_fact", argsJSON: #"{"key":"\#(key)"}"#)
        if case let .missing(_, detail) = read {
            XCTAssertFalse(detail?.hasPrefix("no such key") == true, "find_data handed out a key lookup_fact can't read: \(key)")
        }
    }

    func testFindDataNeedsAQueryAndSaysWhenNothingMatches() async {
        let router = CompactToolRouter(registry: makeRegistry())
        let empty = await router.resolveTool(name: "find_data", argsJSON: #"{}"#)
        guard case let .missing(reason, _) = empty else { return XCTFail("expected missing, got \(empty)") }
        XCTAssertEqual(reason, .invalidParameter)
        let nothing = await router.resolveTool(name: "find_data", argsJSON: #"{"query":"zzqx"}"#)
        guard case let .missing(reason2, _) = nothing else { return XCTFail("expected missing, got \(nothing)") }
        XCTAssertEqual(reason2, .notRecorded)
    }

    // MARK: - Apple's malformed calls

    /// Seen from Apple's on-device model in a simulated run: an object closed
    /// twice, and one with text after it. The arguments it got right count.
    func testArgumentsSurviveAStrayBraceOrTrailingText() {
        let doubled = #"{"kind": "note", "body": "A chorus about the hill.", "user_quote": "Add another"}}"#
        XCTAssertEqual(FactResolverRegistry.stringArgs(fromJSON: doubled)["kind"], "note")
        let trailing = #"{"user_quote": "keep it slow", "id": "5a5895a1"}}}, {"#
        XCTAssertEqual(FactResolverRegistry.stringArgs(fromJSON: trailing)["id"], "5a5895a1")
        let braceInString = #"{"body": "a } inside", "kind": "note"} extra"#
        XCTAssertEqual(FactResolverRegistry.stringArgs(fromJSON: braceInString)["body"], "a } inside")
        XCTAssertTrue(FactResolverRegistry.stringArgs(fromJSON: "not json").isEmpty)
    }

    /// Also seen: a read tool's main value sent bare.
    func testABareValueFillsTheToolsMainOption() {
        XCTAssertEqual(
            FactResolverRegistry.stringArgs(fromJSON: CompactToolRouter.normalizedArgs("segment_lookback_at_current_position", tool: "get_workout_live")),
            ["field": "segment_lookback_at_current_position"]
        )
        XCTAssertEqual(FactResolverRegistry.stringArgs(fromJSON: CompactToolRouter.normalizedArgs(#""trend""#, tool: "get_recovery")), ["which": "trend"])
        XCTAssertEqual(CompactToolRouter.normalizedArgs(#"{"which":"trend"}"#, tool: "get_recovery"), #"{"which":"trend"}"#)
        let byDate = FactResolverRegistry.stringArgs(fromJSON: CompactToolRouter.normalizedArgs("2026-01-05", tool: "get_recovery"))
        XCTAssertEqual(byDate, ["which": "by_date", "date": "2026-01-05"])
        let byPeriod = FactResolverRegistry.stringArgs(fromJSON: CompactToolRouter.normalizedArgs("last_7d", tool: "get_sleep"))
        XCTAssertEqual(byPeriod, ["which": "recent", "period": "last_7d"])
        let option = FactResolverRegistry.stringArgs(fromJSON: CompactToolRouter.normalizedArgs("this_week", tool: "get_training_load"))
        XCTAssertEqual(option, ["which": "this_week"], "a value the tool names itself stays its option")
        XCTAssertEqual(CompactToolRouter.normalizedArgs("hello", tool: "assistant_memory_add"), "hello", "actions are left alone")
    }

    func testEveryReadToolHasABareValueOption() {
        let reads = Set(CompactToolRouter.readTools().map(\.name)).subtracting(["get_today"])
        XCTAssertEqual(reads, Set(CompactToolRouter.bareValueOption.keys))
    }

    // MARK: - Pace in the user's units

    /// A simulated run had the model read 340 s/km as "5:40 per mile";
    /// it is 9:07 per mile. Every pace now carries its display form.
    func testEveryPaceComesWithItsDisplayInTheUsersUnits() {
        let record: FactValue = .record([
            "current_pace_sec_per_km": .double(340),
            "nested": .list([.record(["pace_sec_per_km_at_point": .double(300)])])
        ])
        guard case let .record(fields) = UnitDisplay.annotate(record, units: .init(length: .imperial, temperature: .fahrenheit), now: Date()) else { return XCTFail("expected a record") }
        XCTAssertEqual(text(fields["current_pace_display"]), "9:07 /mi")
        guard case let .list(items) = fields["nested"], case let .record(inner) = items.first else { return XCTFail("nested lost") }
        XCTAssertEqual(text(inner["pace_display_at_point"]), "8:03 /mi", "482.8 s/mi rounds to the nearest second")
        guard case let .record(single) = UnitDisplay.annotate(.double(340), field: "pace_sec_per_km", units: .init(length: .metric, temperature: .celsius), now: Date()) else {
            return XCTFail("a bare pace becomes a record")
        }
        XCTAssertEqual(text(single["pace_display"]), "5:40 /km")
        guard case let .double(seconds) = single["pace_sec_per_km"] else { return XCTFail("the number is kept") }
        XCTAssertEqual(seconds, 340)
    }

    /// Distances, elevations and temperatures come in the user's units too,
    /// and a training pace named without "pace_" still gets its display.
    func testEveryDistanceElevationAndTemperatureComesInTheUsersUnits() {
        let record: FactValue = .record([
            "distance_m": .double(5_000), "elevation_gain_m": .double(100), "wrist_temperature_deviation_c": .double(0.5),
            "weather_temperature_c": .double(20), "threshold_sec_per_km": .double(300), "reverse_split_delta_sec_per_km": .double(12)
        ])
        let imperial = UnitDisplay.Units(length: .imperial, temperature: .fahrenheit)
        guard case let .record(fields) = UnitDisplay.annotate(record, units: imperial, now: Date()) else { return XCTFail("expected a record") }
        XCTAssertEqual(text(fields["distance_display"]), imperial.length.formatDistance(meters: 5_000))
        XCTAssertEqual(text(fields["elevation_gain_display"]), imperial.length.formatElevation(meters: 100))
        XCTAssertEqual(text(fields["wrist_temperature_deviation_display"]), "+0.9 °F", "a deviation converts without the 32")
        XCTAssertEqual(text(fields["weather_temperature_display"]), "68.0 °F")
        XCTAssertEqual(text(fields["threshold_pace_display"]), "8:03 /mi")
        XCTAssertNil(fields["reverse_split_delta_pace_display"], "a gap between paces is not a pace")
        let metric = UnitDisplay.Units(length: .metric, temperature: .celsius)
        guard case let .record(plain) = UnitDisplay.annotate(record, units: metric, now: Date()) else { return XCTFail("expected a record") }
        XCTAssertEqual(text(plain["weather_temperature_display"]), "20.0 °C")
        let summary = AnalyzeDataReport.analyzeDataWithUnitDisplay(.record(["mean": .double(5_000), "difference": .double(-1_000)]), metric: "distance_m", units: imperial)
        guard case let .record(stats) = summary else { return XCTFail("expected a record") }
        XCTAssertEqual(text(stats["mean_display"]), imperial.length.formatDistance(meters: 5_000))
        XCTAssertEqual(text(stats["difference_display"]), imperial.length.formatDistance(meters: -1_000))
    }

    /// A date comes with its weekday and how many days ago it was, so a
    /// model never works a weekday out from ISO text.
    func testEveryDateComesWithItsWeekdayAndDaysAgo() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let twoDaysAgo = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -2, to: now))
        let units = UnitDisplay.Units(length: .metric, temperature: .celsius)
        guard case let .record(fields) = UnitDisplay.annotate(.record(["date": .date(twoDaysAgo)]), units: units, now: now) else { return XCTFail("expected a record") }
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEEE"
        XCTAssertEqual(text(fields["date_weekday"]), weekday.string(from: twoDaysAgo))
        guard case .integer(2)? = fields["date_days_ago"] else { return XCTFail("two days ago, got \(String(describing: fields["date_days_ago"]))") }
    }

    private func text(_ value: FactValue?) -> String? {
        if case let .string(text) = value { return text }
        return nil
    }

    // MARK: - The typed tools name what a coach needs

    func testTheTypedToolsReachTheCoachingHistory() async {
        let router = CompactToolRouter(registry: makeRegistry())
        let calls: [(String, String)] = [
            ("get_training_load", #"{"which":"heat_acclimation"}"#),
            ("get_training_load", #"{"which":"workout_streak"}"#),
            ("get_training_load", #"{"which":"workouts_this_week"}"#),
            ("get_training_load", #"{"which":"hrr_trend_1min","period":"last_30d"}"#),
            ("get_walks", #"{"which":"summary","period":"last_30d"}"#),
            ("get_routes", #"{"field":"next_step"}"#),
            ("get_workout_live", #"{"field":"grade_adjusted_pace_sec_per_km"}"#),
            ("get_workout_live", #"{"field":"aerobic_decoupling_percent"}"#)
        ]
        for (tool, args) in calls {
            let value = await router.resolveTool(name: tool, argsJSON: args)
            if case let .missing(reason, detail) = value {
                XCTAssertNotEqual(reason, .invalidParameter, "\(tool) \(args): \(detail ?? "")")
                XCTAssertFalse(detail?.hasPrefix("no such key") == true, "\(tool) \(args) points at a key that doesn't exist")
            }
        }
    }
}
