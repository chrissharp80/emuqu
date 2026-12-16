@testable import Emuqu
import XCTest

/// `analyze_data` does the arithmetic a question needs (an average, the
/// lowest day, a trend, two days or two periods side by side) in the app,
/// from the records the other read tools return. Each figure here is worked
/// out by hand from the seeded nights and workouts.
@MainActor
final class AnalyzeDataTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnalyzeDataTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that archived nothing leaves no directory to remove.
            }
        }
        return directory
    }

    /// February of last year: a past month, read by its own dates.
    private let year = Calendar.current.component(.year, from: Date()) - 1

    private var month: String { String(format: "%04d-02", year) }

    private func day(_ dayOfMonth: Int) -> String {
        String(format: "%04d-02-%02d", year, dayOfMonth)
    }

    private func date(day dayOfMonth: Int, hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: 2, day: dayOfMonth, hour: hour)) ?? Date()
    }

    private func analysis(at date: Date, rmssd: Double, nadir: Double) -> HRVAnalysisResult {
        let timeDomain = TimeDomainMetrics(meanRR: 1000, sdnn: 55, rmssd: rmssd, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: 12)
        let nonlinear = NonlinearMetrics(sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: 0.8, dfaAlpha1R2: 0.95)
        let ans = ANSMetrics(
            stressIndex: 120, pnsIndex: 0.5, snsIndex: -0.3, readinessScore: 70,
            respirationRate: 14, nocturnalHRDip: 12, daytimeRestingHR: 65, nocturnalMedianHR: 57
        )
        var result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 400, timeDomain: timeDomain,
            frequencyDomain: FrequencyDomainMetrics(vlf: 300, lf: 900, hf: 700, lfHfRatio: 1.3, totalPower: 1900),
            nonlinear: nonlinear, ansMetrics: ans, artifactPercentage: 1, cleanBeatCount: 400, analysisDate: date
        )
        result.overnightNadirHR = nadir
        result.overnightMinHR = nadir - 1
        result.overnightMaxHR = 82
        result.overnightMeanHR = 58
        return result
    }

    /// A night starting at 23:00 on `startDay`, filed under the next day.
    private func night(startDay: Int, rmssd: Double, nadir: Double, restingHR: Double?) -> HRVSession {
        let start = date(day: startDay, hour: 23)
        var session = HRVSession(startDate: start, tags: [], sessionType: .overnight)
        session.endDate = start.addingTimeInterval(8 * 3600)
        session.state = .complete
        session.hrvDataQuality = .good
        session.recoveryScore = 70
        session.analysisResult = analysis(at: start, rmssd: rmssd, nadir: nadir)
        if let restingHR {
            session.vitalsSnapshot = RecoveryVitals(
                respiratoryRate: 14.5, respiratoryRateBaseline: 14, oxygenSaturation: 97, oxygenSaturationMin: 93,
                wristTemperature: 0.2, wristTemperatureBaseline: 0.1, restingHeartRate: restingHR
            )
        }
        return session
    }

    private func workout(_ sport: Sport, day dayOfMonth: Int, distance: Double) -> HRVSession {
        let start = date(day: dayOfMonth, hour: 17)
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(45 * 60)
        session.state = .complete
        var metadata = WorkoutMetadata(sport: sport)
        metadata.distanceMeters = distance
        session.workoutMetadata = metadata
        return session
    }

    /// Nights filed Feb 10, 11 and 13 (none on the 12th; the 13th has no
    /// vitals), two runs and a walk.
    private func makeRouter() throws -> CompactToolRouter {
        let archive = SessionArchive(directory: temporaryDirectory())
        let sessions = [
            night(startDay: 9, rmssd: 40, nadir: 50, restingHR: 52),
            night(startDay: 10, rmssd: 44, nadir: 46, restingHR: 50),
            night(startDay: 12, rmssd: 48, nadir: 48, restingHR: nil),
            workout(.run, day: 5, distance: 5000), workout(.walk, day: 6, distance: 3000), workout(.run, day: 7, distance: 8000)
        ]
        for session in sessions {
            _ = try archive.archive(session, skipSameNightMerge: true)
        }
        let registry = AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(.current))
        return CompactToolRouter(registry: registry)
    }

    private func analyze(_ router: CompactToolRouter, _ args: [String: String]) async throws -> [String: FactValue] {
        let json = String(data: try JSONSerialization.data(withJSONObject: args), encoding: .utf8) ?? "{}"
        let value = await router.resolveTool(name: "analyze_data", argsJSON: json)
        guard case let .record(fields) = value else {
            XCTFail("analyze_data \(args) gave \(value)")
            return [:]
        }
        return fields
    }

    private func number(_ value: FactValue?) -> Double? {
        switch value {
        case let .double(number)?: number
        case let .integer(number)?: Double(number)
        default: nil
        }
    }

    private func text(_ value: FactValue?) -> String? {
        if case let .string(text)? = value { return text }
        return nil
    }

    private func texts(_ value: FactValue?) -> [String] {
        guard case let .list(items)? = value else { return [] }
        return items.compactMap(text)
    }

    // MARK: - Summary

    func testSummaryOfAPastMonthGivesMeanAndTheLowestAndHighestDays() async throws {
        let fields = try await analyze(makeRouter(), ["metric": "overnight_nadir_hr_bpm", "period": month])
        XCTAssertEqual(number(fields["n"]), 3)
        XCTAssertEqual(number(fields["mean"]), 48)
        XCTAssertEqual(number(fields["median"]), 48)
        XCTAssertEqual(number(fields["sum"]), 144)
        XCTAssertEqual(number(fields["stdev"]), 2)
        XCTAssertEqual(number(fields["min"]), 46)
        XCTAssertEqual(text(fields["min_date"]), day(11), "the lowest nadir is the night filed under the 11th")
        XCTAssertEqual(number(fields["max"]), 50)
        XCTAssertEqual(text(fields["max_date"]), day(10))
        XCTAssertEqual(text(fields["unit"]), "bpm")
        XCTAssertEqual(text(fields["source_lookup"]), "hrv.recent(\(month))")
        guard case let .list(values)? = fields["values"] else { return XCTFail("values are listed for three days") }
        XCTAssertEqual(values.count, 3)
    }

    func testABareValueIsTheMetric() {
        XCTAssertEqual(FactResolverRegistry.stringArgs(fromJSON: CompactToolRouter.normalizedArgs("rmssd_ms", tool: "analyze_data")), ["metric": "rmssd_ms"])
    }

    // MARK: - Missing days

    func testDaysWithoutAValueAndWithoutARecordingAreNamed() async throws {
        let range = "\(day(10))..\(day(13))"
        let fields = try await analyze(makeRouter(), ["metric": "resting_heart_rate_bpm", "period": range])
        XCTAssertEqual(number(fields["n"]), 2)
        XCTAssertEqual(number(fields["mean"]), 51)
        XCTAssertEqual(texts(fields["dates_without_value"]), [day(13)], "the 13th was recorded without vitals")
        XCTAssertEqual(texts(fields["dates_without_recording"]), [day(12)], "nothing was recorded on the 12th")
    }

    // MARK: - Months

    /// Past 31 values the list stops; each calendar month the values fall in
    /// comes back instead, so a month-by-month question is one call.
    func testAPeriodTooLongToListGivesEachMonth() throws {
        let march = (1 ... 20).map { AnalyzeDataPoint(analyzeDay: String(format: "2025-03-%02d", $0), analyzeAmount: Double(30 + $0)) }
        let april = (1 ... 12).map { AnalyzeDataPoint(analyzeDay: String(format: "2025-04-%02d", $0), analyzeAmount: 60) }
        guard case let .list(months)? = AnalyzeDataReport.analyzeDataMonthsList(march + april) else {
            return XCTFail("32 values give months")
        }
        let records = months.compactMap { month -> [String: FactValue]? in
            guard case let .record(fields) = month else { return nil }
            return fields
        }
        XCTAssertEqual(records.compactMap { text($0["month"]) }, ["2025-03", "2025-04"])
        // March: 31 ... 50, mean and median 40.5, lowest on the 1st, highest on the 20th.
        XCTAssertEqual(number(records[0]["n"]), 20)
        XCTAssertEqual(number(records[0]["mean"]), 40.5)
        XCTAssertEqual(number(records[0]["median"]), 40.5)
        XCTAssertEqual(text(records[0]["min_date"]), "2025-03-01")
        XCTAssertEqual(text(records[0]["max_date"]), "2025-03-20")
        XCTAssertEqual(number(records[1]["n"]), 12)
        XCTAssertEqual(number(records[1]["mean"]), 60)
        XCTAssertEqual(text(records[1]["last_date"]), "2025-04-12")
    }

    func testAPeriodShortEnoughToListHasNoMonths() {
        let points = (1 ... 31).map { AnalyzeDataPoint(analyzeDay: String(format: "2025-03-%02d", $0), analyzeAmount: 50) }
        XCTAssertNil(AnalyzeDataReport.analyzeDataMonthsList(points))
        XCTAssertNotNil(AnalyzeDataReport.analyzeDataValuesList(points))
    }

    // MARK: - Trend

    func testTrendIsTheLeastSquaresSlopeOverTheDays() async throws {
        let fields = try await analyze(makeRouter(), ["metric": "rmssd_ms", "op": "trend", "period": "\(day(10))..\(day(13))"])
        // x = 0, 1, 3 days; y = 40, 44, 48: slope = 12 / (14/3) = 2.5714 per day.
        XCTAssertEqual(number(fields["slope_per_day"]), 2.57)
        XCTAssertEqual(number(fields["slope_per_week"]), 18)
        XCTAssertEqual(number(fields["first_value"]), 40)
        XCTAssertEqual(text(fields["first_date"]), day(10))
        XCTAssertEqual(number(fields["last_value"]), 48)
        XCTAssertEqual(text(fields["last_date"]), day(13))
        XCTAssertEqual(number(fields["change"]), 8)
    }

    // MARK: - Comparisons

    func testCompareDatesGivesEachValueTheDifferenceAndPercent() async throws {
        let fields = try await analyze(makeRouter(), ["metric": "overnight_nadir_hr_bpm", "op": "compare_dates", "date_a": day(10), "date_b": day(11)])
        XCTAssertEqual(number(fields["value_a"]), 50)
        XCTAssertEqual(number(fields["value_b"]), 46)
        XCTAssertEqual(number(fields["difference"]), -4)
        XCTAssertEqual(number(fields["percent_change"]), -8)
        XCTAssertEqual(text(fields["source_lookup_a"]), "hrv.by_date(\(day(10)))")
    }

    func testCompareDatesSaysWhichDayHadNoValue() async throws {
        let fields = try await analyze(makeRouter(), ["metric": "overnight_nadir_hr_bpm", "op": "compare_dates", "date_a": day(10), "date_b": day(12)])
        XCTAssertEqual(number(fields["value_a"]), 50)
        XCTAssertEqual(texts(fields["dates_without_value"]), [day(12)])
        guard case .missing? = fields["difference"] else { return XCTFail("no difference without both values: \(String(describing: fields["difference"]))") }
    }

    func testComparePeriodsGivesEachMeanTheDifferenceAndPercent() async throws {
        let args = ["metric": "rmssd_ms", "op": "compare_periods", "period_a": "\(day(10))..\(day(11))", "period_b": day(13)]
        let fields = try await analyze(makeRouter(), args)
        guard case let .record(first)? = fields["period_a"], case let .record(second)? = fields["period_b"] else { return XCTFail("both periods are records: \(fields)") }
        XCTAssertEqual(number(first["mean"]), 42)
        XCTAssertEqual(number(first["n"]), 2)
        XCTAssertEqual(number(second["mean"]), 48)
        XCTAssertEqual(number(fields["difference"]), 6)
        XCTAssertEqual(number(fields["percent_change"]), 14.3, "6 / 42 = 14.29 percent")
    }

    // MARK: - Workouts

    func testSportKeepsOneSportsWorkouts() async throws {
        let router = try makeRouter()
        let runs = try await analyze(router, ["metric": "distance_m", "period": month, "sport": "run"])
        XCTAssertEqual(number(runs["n"]), 2)
        XCTAssertEqual(number(runs["mean"]), 6500)
        XCTAssertEqual(number(runs["sum"]), 13000)
        XCTAssertEqual(number(runs["min"]), 5000)
        XCTAssertEqual(text(runs["min_date"]), day(5))
        XCTAssertEqual(text(runs["source_lookup"]), "workout.list(\(month),run)")
        let all = try await analyze(router, ["metric": "distance_m", "period": month])
        XCTAssertEqual(number(all["n"]), 3)
        XCTAssertEqual(number(all["min"]), 3000)
    }

    private func makeRouter(_ sessions: [HRVSession]) throws -> CompactToolRouter {
        let archive = SessionArchive(directory: temporaryDirectory())
        for session in sessions { _ = try archive.archive(session, skipSameNightMerge: true) }
        return CompactToolRouter(registry: AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(.current)))
    }

    func testARunCoversTreadmillAndTrailRunsAndARideIndoorOnes() async throws {
        let router = try makeRouter([
            workout(.run, day: 5, distance: 5000), workout(.treadmill, day: 6, distance: 6000), workout(.trailRun, day: 7, distance: 7000),
            workout(.indoorBike, day: 8, distance: 20000), workout(.walk, day: 9, distance: 3000)
        ])
        let expected = [("run", 3.0), ("outdoor_run", 2), ("outdoor_bike", 0), ("treadmill", 1), ("trail_run", 1), ("bike", 1), ("walk", 1)]
        for (sport, count) in expected {
            guard case let .record(fields) = await router.resolveAnalyzeData(args: ["metric": "distance_m", "period": month, "sport": sport]) else {
                XCTAssertEqual(count, 0, sport)
                continue
            }
            XCTAssertEqual(number(fields["n"]), count, sport)
        }
        guard case .record = await router.registry.resolveAsync("workout.by_date(\(day(6)),run)") else { return XCTFail("the run on the 6th was on a treadmill") }
    }

    // MARK: - Nights, naps and clock times

    private func reading(_ type: SessionType, day dayOfMonth: Int, minutes: Double, rmssd: Double) -> HRVSession {
        let start = date(day: dayOfMonth, hour: 14)
        var session = HRVSession(startDate: start, tags: [], sessionType: type)
        session.endDate = start.addingTimeInterval(minutes * 60)
        session.state = .complete
        session.hrvDataQuality = .good
        session.analysisResult = analysis(at: start, rmssd: rmssd, nadir: 60)
        return session
    }

    func testANapOrQuickReadingIsNotANightUnlessThereAreNoNights() async throws {
        let short = [reading(.nap, day: 15, minutes: 75, rmssd: 90), reading(.quick, day: 16, minutes: 3, rmssd: 80)]
        let mixed = try await analyze(makeRouter([night(startDay: 9, rmssd: 40, nadir: 50, restingHR: 52)] + short), ["metric": "rmssd_ms", "period": month])
        XCTAssertEqual(number(mixed["n"]), 1)
        XCTAssertEqual(number(mixed["mean"]), 40)
        let only = try await analyze(makeRouter(short), ["metric": "rmssd_ms", "period": month])
        XCTAssertEqual(number(only["n"]), 2)
        XCTAssertEqual(texts(only["session_types"]), ["nap", "quick"])
    }

    func testNapsHaveALength() async throws {
        let naps = [reading(.nap, day: 15, minutes: 75, rmssd: 90), reading(.nap, day: 18, minutes: 30, rmssd: 80)]
        let fields = try await analyze(makeRouter(naps), ["metric": "nap_length_minutes", "period": "all_time"])
        XCTAssertEqual(number(fields["n"]), 2)
        XCTAssertEqual(number(fields["max"]), 75)
        XCTAssertEqual(text(fields["max_date"]), day(15))
        XCTAssertEqual(text(fields["first_date"]), day(15))
    }

    func testALimitCountsEachSide() async throws {
        let fields = try await analyze(makeRouter(), ["metric": "rmssd_ms", "period": month, "limit": "44"])
        XCTAssertEqual([fields["n_above_limit"], fields["n_at_or_above_limit"], fields["n_below_limit"], fields["n_at_or_below_limit"]].map(number), [1, 2, 1, 2])
        let value = try await makeRouter().resolveTool(name: "analyze_data", argsJSON: #"{"metric":"rmssd_ms","limit":"7 hours"}"#)
        guard case .missing(.invalidParameter, _) = value else { return XCTFail("a limit that is not a number: \(value)") }
    }

    /// Bedtimes 23:30, 00:30 and 00:00: midnight on average, one before it.
    func testBedtimesAverageAcrossMidnight() {
        var series = AnalyzeDataSeries(analyzeSourceKey: "")
        let items = [(10, 9, 23, 30), (11, 11, 0, 30), (12, 12, 0, 0)].map { filed, startDay, hour, minute in
            let time = date(day: startDay, hour: hour).addingTimeInterval(Double(minute) * 60)
            return AnalyzeDataItem(analyzeDay: day(filed), analyzeStart: time, analyzeKind: nil, analyzeDuration: 0, analyzeFields: ["in_bed_start_iso": .date(time)])
        }
        series = AnalyzeDataReport.analyzeDataFilled(series, items: items, metric: "in_bed_start_iso", recordedDays: [])
        guard case let .record(fields) = AnalyzeDataClock.analyzeClockDisplay(.record(AnalyzeDataReport.analyzeDataSummaryFields(series))) else { return XCTFail("not a record") }
        XCTAssertEqual(text(fields["mean"]), "00:00")
        XCTAssertEqual(text(fields["min"]), "23:30")
        XCTAssertEqual(text(fields["max"]), "00:30")
        XCTAssertEqual(number(fields["stdev"]), 30)
        XCTAssertNil(fields["sum"])
        guard let limit = AnalyzeDataReport.analyzeDataLimit("00:00", metric: "in_bed_start_iso") else { return XCTFail("00:00 is a time") }
        let counts = AnalyzeDataReport.analyzeDataLimitFields(series.analyzePoints, limit: limit, metric: "in_bed_start_iso")
        XCTAssertEqual(number(counts["n_before_limit"]), 1)
        XCTAssertEqual(number(counts["n_at_or_after_limit"]), 2)
    }

    // MARK: - Bad arguments

    func testAnUnknownMetricIsAnInvalidArgument() async throws {
        let router = try makeRouter()
        let value = await router.resolveTool(name: "analyze_data", argsJSON: #"{"metric":"not_a_field"}"#)
        guard case let .missing(reason, _) = value else { return XCTFail("expected missing, got \(value)") }
        XCTAssertEqual(reason, .invalidParameter)
    }

    /// A lookup that failed is `analyze_data`'s failure; only an empty one
    /// (`.notRecorded`) is read as no data.
    func testAFailedLookupIsHandedBackNotReadAsEmpty() {
        let failed: FactValue = .missing(reason: .internalError, detail: "the archive could not be read")
        guard case .missing(.internalError, _)? = CompactToolRouter.analyzeDataFailure(failed) else {
            return XCTFail("a failed lookup was read as no data")
        }
        XCTAssertNil(CompactToolRouter.analyzeDataFailure(.missing(reason: .notRecorded, detail: "nothing that day")))
        XCTAssertNil(CompactToolRouter.analyzeDataFailure(.list([])))
    }
}
