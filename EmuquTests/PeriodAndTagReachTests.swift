import CoreLocation
@testable import Emuqu
import XCTest

/// The assistant has to reach any stretch of the user's history: a month
/// last year reads that month and nothing after it, a long list keeps the
/// field asked for or comes back cut with markers instead of failing, tags
/// are filed under the same night `session.by_date` uses, and archived
/// trails are reachable by day and by period.
@MainActor
final class PeriodAndTagReachTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PeriodAndTagReachTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that archived nothing leaves no directory to remove.
            }
        }
        return directory
    }

    /// Last year, so every seeded month is in the past.
    private let year = Calendar.current.component(.year, from: Date()) - 1

    private func date(month: Int, day: Int, hour: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? Date()
    }

    private func iso(month: Int, day: Int) -> String {
        FactLocalDay.formatter().string(from: date(month: month, day: day, hour: 12))
    }

    private var february: String { String(format: "%04d-02", year) }

    private func analysis(at date: Date, rmssd: Double) -> HRVAnalysisResult {
        let timeDomain = TimeDomainMetrics(meanRR: 1000, sdnn: 55, rmssd: rmssd, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: 12)
        let nonlinear = NonlinearMetrics(sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: 0.8, dfaAlpha1R2: 0.95)
        var result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 400, timeDomain: timeDomain,
            frequencyDomain: FrequencyDomainMetrics(vlf: 300, lf: 900, hf: 700, lfHfRatio: 1.3, totalPower: 1900),
            nonlinear: nonlinear, ansMetrics: nil, artifactPercentage: 1, cleanBeatCount: 400, analysisDate: date
        )
        result.overnightMinHR = 46
        return result
    }

    private func night(startingAt start: Date, tags: [ReadingTag] = []) -> HRVSession {
        var session = HRVSession(startDate: start, tags: tags, sessionType: .overnight)
        session.endDate = start.addingTimeInterval(8 * 3600)
        session.state = .complete
        session.hrvDataQuality = .good
        session.recoveryScore = 7
        session.analysisResult = analysis(at: start, rmssd: tags.isEmpty ? 45 : 36)
        return session
    }

    /// Nights around February: one starting Jan 31 at 23:00 (its midpoint is
    /// Feb 1), Feb 10, one starting Feb 28 at 23:00 (filed under Mar 1) and
    /// Mar 5. Only the first two are February's. The two tagged nights have
    /// RMSSD 36, the others 45.
    private func makeRegistry(services: FactServices = FactServices(.current)) throws -> (FactResolverRegistry, [HRVSession]) {
        let archive = SessionArchive(directory: temporaryDirectory())
        let alcohol = ReadingTag(name: "Alcohol", colorHex: "#FF0000")
        let nights = [
            night(startingAt: date(month: 1, day: 31, hour: 23), tags: [alcohol]),
            night(startingAt: date(month: 2, day: 10, hour: 1)),
            night(startingAt: date(month: 2, day: 28, hour: 23), tags: [alcohol]),
            night(startingAt: date(month: 3, day: 5, hour: 1))
        ]
        for item in nights {
            _ = try archive.archive(item, skipSameNightMerge: true)
        }
        return (AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: services), nights)
    }

    private func items(_ value: FactValue, file: StaticString = #filePath, line: UInt = #line) -> [[String: FactValue]] {
        guard case let .list(list) = value else {
            XCTFail("expected a list, got \(value)", file: file, line: line)
            return []
        }
        return list.compactMap { item in
            if case let .record(fields) = item { return fields }
            return nil
        }
    }

    private func dates(_ records: [[String: FactValue]]) -> Set<Date> {
        Set(records.compactMap { record in
            if case let .date(date) = record["date"] { return date }
            return nil
        })
    }

    private func strings(_ records: [[String: FactValue]], _ field: String) -> [String] {
        records.compactMap { record in
            if case let .string(text) = record[field] { return text }
            return nil
        }
    }

    // MARK: - The container's clock

    /// With the container's clock set to a past moment, a rolling period
    /// counts back from that moment and `app.now` states it, so a question
    /// asked as of a past day reads the history it had then.
    func testRollingPeriodsAndAppNowReadTheContainersClock() async throws {
        let moment = date(month: 2, day: 12, hour: 12)
        let dependencies = AppDependencies()
        dependencies.overrides.clock = { moment }
        let (registry, nights) = try makeRegistry(services: FactServices(dependencies))
        XCTAssertEqual(registry.now(), moment)
        let week = await registry.resolveAsync("hrv.recent(7d)")
        XCTAssertEqual(dates(items(week)), [nights[1].startDate], "seven days back from Feb 12 hold only the Feb 10 night")
        guard case let .string(today) = await registry.resolveAsync("app.now.local_date") else { return XCTFail("app.now.local_date is a day") }
        XCTAssertEqual(today, iso(month: 2, day: 12))
    }

    // MARK: - Past date ranges

    func testAMonthLastYearReadsOnlyThatMonthsNightsAndEndsInThePast() async throws {
        let (registry, nights) = try makeRegistry()
        let interval = try XCTUnwrap(PeriodParser.interval(for: february, now: Date()))
        XCTAssertEqual(interval.start, date(month: 2, day: 1))
        XCTAssertEqual(interval.end, date(month: 3, day: 1), "the month ends after its last day")
        XCTAssertLessThan(interval.end, Date(), "a past month ends in the past, not now")
        XCTAssertNil(PeriodParser.invalidPeriod(february, now: Date()))
        let router = CompactToolRouter(registry: registry)
        let value = await router.resolveTool(name: "get_hrv", argsJSON: #"{"which":"recent","period":"\#(february)"}"#)
        XCTAssertEqual(dates(items(value)), [nights[0].startDate, nights[1].startDate], "February's nights by midpoint, none from March")
    }

    func testADayRangeIsInclusiveAndAYearCoversItsNights() async throws {
        let (registry, nights) = try makeRegistry()
        let range = "\(iso(month: 2, day: 1))..\(iso(month: 2, day: 10))"
        let ranged = await registry.resolveAsync("hrv.recent(\(range))")
        XCTAssertEqual(dates(items(ranged)), [nights[0].startDate, nights[1].startDate], "both end days are in the range")
        let year = await registry.resolveAsync("hrv.recent(\(self.year))")
        XCTAssertEqual(items(year).count, 4)
        XCTAssertNotNil(PeriodParser.invalidPeriod("\(iso(month: 2, day: 10))..\(iso(month: 2, day: 1))", now: Date()), "a range that runs backwards is invalid")
    }

    // MARK: - Field projection

    func testAFieldTailKeepsTheAskedFieldAndWhichNightItIs() async throws {
        let (registry, _) = try makeRegistry()
        let router = CompactToolRouter(registry: registry)
        let value = await router.resolveTool(name: "lookup_fact", argsJSON: #"{"key":"hrv.recent(\#(february)).overnight_min_hr_bpm"}"#)
        let records = items(value)
        XCTAssertEqual(records.count, 2)
        for record in records {
            guard case .double(46) = record["overnight_min_hr_bpm"] else { return XCTFail("the asked field is kept, got \(record)") }
            XCTAssertEqual(
                Set(record.keys), ["date", "date_weekday", "date_days_ago", "day", "woke_on", "session_type", "overnight_min_hr_bpm"],
                "only the field and the night's identity, the date with its weekday and days ago"
            )
        }
    }

    // MARK: - Oversize lists

    func testAnOversizeListComesBackAsTheNewestItemsWithMarkers() throws {
        let (registry, _) = try makeRegistry()
        let padding = String(repeating: "x", count: 400)
        let list: [FactValue] = (0 ..< 400).map { offset in
            .record(["date": .date(Date(timeIntervalSince1970: Double(1_000_000 - offset) * 86400)), "note": .string(padding)])
        }
        let value = registry.gatedReadResult(toolName: "get_hrv", argsJSON: "{}", value: .list(list), elapsed: 0)
        guard case let .record(fields) = value, case let .list(kept) = fields["items"] else {
            return XCTFail("an oversize list is cut, not refused; got \(value)")
        }
        guard case .boolean(true) = fields["truncated"], case let .integer(omitted) = fields["omitted_count"] else {
            return XCTFail("the cut list carries truncated and omitted_count")
        }
        XCTAssertGreaterThan(omitted, 0)
        XCTAssertEqual(kept.count + omitted, list.count)
        XCTAssertLessThanOrEqual(value.toolResultJSON(asOf: Date()).utf8.count, FactResolverRegistry.outputSizeCapBytes)
        guard case let .record(first) = kept.first, case let .record(newest) = list.first else { return XCTFail("records expected") }
        XCTAssertEqual(first["date"].map(String.init(describing:)), newest["date"].map(String.init(describing:)), "the newest items are kept")
    }

    // MARK: - Tags by the midpoint day

    func testTagsAreFiledUnderTheNightsMidpointDay() async throws {
        let (registry, nights) = try makeRegistry()
        let startDay = await registry.resolveAsync("tags.list_active(\(iso(month: 1, day: 31)))")
        guard case .missing = startDay else { return XCTFail("a night starting at 23:00 is not its start day's, got \(startDay)") }
        let midpointDay = await registry.resolveAsync("tags.list_active(\(iso(month: 2, day: 1)))")
        guard case let .list(names) = midpointDay, names.count == 1, case .string("Alcohol") = names.first else {
            return XCTFail("the night is filed under its midpoint day, got \(midpointDay)")
        }
        let listed = items(await registry.resolveAsync("tags.list(\(february))"))
        XCTAssertEqual(strings(listed, "session_id"), [nights[0].id.uuidString], "only February's tagged night; Feb 28's is March's")
        XCTAssertEqual(strings(listed, "date"), [iso(month: 2, day: 1)])
        let tagged = items(await registry.resolveAsync("tags.tagged_in_period(Alcohol,\(year))"))
        XCTAssertEqual(strings(tagged, "session_id"), [nights[2].id.uuidString, nights[0].id.uuidString], "every tagged night in the period, newest first")
        let counted = await registry.resolveAsync("tags.count_in_period(Alcohol,\(february))")
        guard case .integer(1) = counted else { return XCTFail("the count uses the same day rule, got \(counted)") }
    }

    // MARK: - With and without a tag

    private func number(_ value: FactValue?) -> Double? {
        switch value {
        case let .double(number)?: number
        case let .integer(number)?: Double(number)
        default: nil
        }
    }

    /// "Is my HRV lower after alcohol": the tagged nights against the rest,
    /// computed by the app, not by reading a list of nights.
    func testATagIsComparedWithTheNightsWithoutIt() async throws {
        let (registry, _) = try makeRegistry()
        let router = CompactToolRouter(registry: registry)
        let args = #"{"metric":"rmssd_ms","op":"compare_tag","tag":"Alcohol","period":"\#(year)"}"#
        guard case let .record(fields) = await router.resolveTool(name: "analyze_data", argsJSON: args) else { return XCTFail("expected a record") }
        guard case let .record(with)? = fields["with_tag"], case let .record(without)? = fields["without_tag"] else {
            return XCTFail("both sides are returned: \(fields)")
        }
        XCTAssertEqual(number(with["n"]), 2)
        XCTAssertEqual(number(with["mean"]), 36)
        XCTAssertEqual(number(without["n"]), 2)
        XCTAssertEqual(number(without["mean"]), 45)
        XCTAssertEqual(number(fields["difference"]), -9, "with minus without")
        XCTAssertEqual(number(fields["percent_change"]), -20)
        let missing = await router.resolveTool(name: "analyze_data", argsJSON: #"{"metric":"rmssd_ms","op":"compare_tag"}"#)
        guard case .missing(.invalidParameter, _) = missing else { return XCTFail("a comparison needs a tag, got \(missing)") }
    }

    // MARK: - Normal range and help

    /// The summary gives the normal range the Trends screen shades, in log
    /// space for HRV, and the Help Center answers by its articles.
    func testTheSummaryGivesTheNormalRangeAndTheHelpCenterIsSearchable() async throws {
        let (registry, _) = try makeRegistry()
        let router = CompactToolRouter(registry: registry)
        guard case let .record(summary) = await router.resolveTool(name: "analyze_data", argsJSON: #"{"metric":"rmssd_ms","period":"\#(year)"}"#) else {
            return XCTFail("a summary record")
        }
        let low = try XCTUnwrap(number(summary["normal_range_low"])), high = try XCTUnwrap(number(summary["normal_range_high"]))
        XCTAssertLessThan(low, 40.2, "below the log-space mean of 36 and 45")
        XCTAssertGreaterThan(high, 40.2)
        XCTAssertEqual(low * high, 36 * 45, accuracy: 2, "symmetric in log space: low × high is the geometric mean squared")
        let found = await registry.resolveAsync("app.help.search(get me back)")
        guard case let .list(articles) = found, case let .record(first)? = articles.first else { return XCTFail("the Get Me Back article, got \(found)") }
        XCTAssertTrue(strings([first], "title").first?.localizedCaseInsensitiveContains("get me back") == true || strings([first], "text").first?.lowercased().contains("get me back") == true)
    }

    // MARK: - Sample data

    /// A demo night says so, so the coach never reads Emuqu's sample data as
    /// the user's own.
    func testADemoNightIsMarkedSampleData() async throws {
        let archive = SessionArchive(directory: temporaryDirectory())
        _ = try archive.archive(night(startingAt: date(month: 2, day: 10, hour: 1), tags: [DemoSessionSeeder.demoTag]), skipSameNightMerge: true)
        _ = try archive.archive(night(startingAt: date(month: 2, day: 12, hour: 1)), skipSameNightMerge: true)
        let registry = AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(.current))
        let records = items(await registry.resolveAsync("hrv.recent(\(february))"))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.filter { if case .boolean(true)? = $0["sample_data"] { true } else { false } }.count, 1, "only the demo night is marked")
    }

    // MARK: - Readiness, settings, recovery trend

    /// The Dashboard hero's live readiness, the coach settings and the
    /// heart-rate recovery trend each answer from a typed tool.
    func testReadinessNowTheCoachSettingsAndTheRecoveryTrendAnswerFromTypedTools() async throws {
        let (registry, _) = try makeRegistry()
        let router = CompactToolRouter(registry: registry)
        guard case let .record(readiness) = await router.resolveTool(name: "get_recovery", argsJSON: #"{"which":"readiness_now"}"#) else {
            return XCTFail("readiness now is a record")
        }
        XCTAssertEqual(number(readiness["morning_recovery"]), 70, "the latest night's score, on the 0-100 scale")
        XCTAssertNotNil(readiness["score"])
        guard case let .record(settings) = await router.resolveTool(name: "get_user", argsJSON: #"{"field":"settings"}"#) else {
            return XCTFail("the settings bundle is a record")
        }
        XCTAssertEqual(strings([settings], "training_goal"), ["maintain"])
        for key in ["turn_by_turn_alerts_enabled", "mile_marker_alerts_enabled", "coach_alerts_enabled", "heat_tracking_enabled", "hrr_from_peak", "intentional_overreach_active"] {
            guard case .boolean? = settings[key] else { return XCTFail("\(key) is in the settings bundle") }
        }
        let trend = await router.resolveTool(name: "get_training_load", argsJSON: #"{"which":"hrr_trend","period":"30d"}"#)
        if case .missing(.invalidParameter, let detail) = trend { XCTFail("hrr_trend reaches the trend fact, got \(detail ?? "")") }
    }

    // MARK: - Which night a record is

    /// A night that starts before midnight is named by the day it is filed
    /// under and the day the user woke, not only its evening start.
    func testANightSaysTheDayItIsFiledUnderAndTheDayTheUserWoke() async throws {
        let (registry, nights) = try makeRegistry()
        let records = items(await registry.resolveAsync("hrv.recent(\(february))"))
        let first = try XCTUnwrap(records.first { record in
            if case let .date(date) = record["date"] { return date == nights[0].startDate }
            return false
        })
        XCTAssertEqual(strings([first], "day"), [iso(month: 2, day: 1)])
        XCTAssertEqual(strings([first], "woke_on"), [iso(month: 2, day: 1)], "Jan 31 at 23:00 into Feb 1 at 07:00")
        let description = registry.namespaces.flatMap(\.entries).first { $0.keyPattern == "hrv.recent($period)" }?.entryDescription ?? ""
        XCTAssertTrue(description.contains("woke_on is the local day the recording ended"), "the description says what woke_on means")
    }

    // MARK: - Breadcrumbs by date

    private func trail(startedAt start: Date, label: String) -> BreadcrumbTrail {
        let fixes = (0 ..< 3).map { step in
            BreadcrumbFix(from: CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 45 + Double(step) * 0.001, longitude: -122),
                altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1, course: -1, speed: -1,
                timestamp: start.addingTimeInterval(Double(step) * 600)
            ))
        }
        return BreadcrumbTrail(startedAt: start, origin: fixes.first, fixes: fixes, label: label)
    }

    func testArchivedTrailsResolveByDateAndByPeriod() async throws {
        let store = BreadcrumbStore(fileURL: temporaryDirectory().appendingPathComponent("Breadcrumbs/active.json"))
        store.archive(trail(startedAt: date(month: 2, day: 20, hour: 9), label: "Cedar Falls"))
        store.archive(trail(startedAt: date(month: 3, day: 2, hour: 9), label: "River loop"))
        let dependencies = AppDependencies()
        dependencies.overrides.breadcrumbStore = store
        let (registry, _) = try makeRegistry(services: FactServices(dependencies))
        let router = CompactToolRouter(registry: registry)
        let onDay = items(await router.resolveTool(name: "get_breadcrumbs", argsJSON: #"{"field":"by_date(\#(iso(month: 2, day: 20)))"}"#))
        XCTAssertEqual(strings(onDay, "label"), ["Cedar Falls"])
        XCTAssertEqual(strings(onDay, "date"), [iso(month: 2, day: 20)])
        guard case let .integer(seconds) = onDay.first?["duration_seconds"] else { return XCTFail("the trail's duration is given") }
        XCTAssertEqual(seconds, 1200)
        let inFebruary = items(await registry.resolveAsync("breadcrumb.list(\(february))"))
        XCTAssertEqual(strings(inFebruary, "label"), ["Cedar Falls"], "March's trail is outside February")
    }
}
