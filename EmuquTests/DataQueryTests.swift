@testable import Emuqu
import SQLite3
import XCTest

/// `data_query` answers one read-only SELECT over the app's recordings. The
/// statistics are worked out by hand, the guards are tried with the writes a
/// query could attempt, and the tool is run end to end over seeded nights.
@MainActor
final class DataQueryTests: XCTestCase {
    // MARK: - Statistics

    func testMedianIsTheMiddleValueOrTheMeanOfTheTwoMiddleOnes() {
        XCTAssertEqual(DataQueryMath.median([10, 1, 2]), 2)
        XCTAssertEqual(DataQueryMath.median([4, 1, 3, 2]), 2.5)
        XCTAssertNil(DataQueryMath.median([]))
    }

    func testStandardDeviationIsTheSampleOne() throws {
        // Mean 5; squares 9+1+1+9 = 20; 20 / (4 − 1) = 6.667; root 2.582.
        XCTAssertEqual(try XCTUnwrap(DataQueryMath.sampleStandardDeviation([2, 4, 6, 8])), 2.582, accuracy: 0.001)
        XCTAssertNil(DataQueryMath.sampleStandardDeviation([5]))
    }

    func testPercentileInterpolatesBetweenRanks() {
        XCTAssertEqual(DataQueryMath.percentile([10, 20, 30, 40], at: 0), 10)
        XCTAssertEqual(DataQueryMath.percentile([10, 20, 30, 40], at: 100), 40)
        // Rank 0.25 · 3 = 0.75: 10 + 0.75 · 10.
        XCTAssertEqual(DataQueryMath.percentile([10, 20, 30, 40], at: 25), 17.5)
        XCTAssertNil(DataQueryMath.percentile([1, 2], at: 101))
    }

    func testLineIsTheLeastSquaresFit() throws {
        let exact = try XCTUnwrap(DataQueryMath.line(x: [0, 1, 2], y: [1, 3, 5]))
        XCTAssertEqual(exact, DataQueryMath.Line(slope: 2, intercept: 1, rSquared: 1))
        // x 0,1,3 and y 40,44,48: slope = 12 / (14/3) = 2.571.
        XCTAssertEqual(try XCTUnwrap(DataQueryMath.line(x: [0, 1, 3], y: [40, 44, 48])).slope, 2.571, accuracy: 0.001)
        XCTAssertNil(DataQueryMath.line(x: [1, 1], y: [2, 3]), "every x the same has no line")
    }

    // MARK: - Cells

    func testRecordValuesBecomeTheCellsSQLiteStores() {
        XCTAssertEqual(DataQueryCell.cell(from: .boolean(true)), .integer(1))
        XCTAssertEqual(DataQueryCell.cell(from: .durationSec(90)), .integer(90))
        XCTAssertEqual(DataQueryCell.cell(from: .double(.nan)), .null)
        XCTAssertEqual(DataQueryCell.cell(from: .missing(reason: .notRecorded)), .null)
        XCTAssertEqual(DataQueryCell.cell(from: .list([.string("alcohol"), .string("late meal")])), .text(#"["alcohol","late meal"]"#))
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 23, minute: 5, second: 6)) ?? Date()
        XCTAssertEqual(DataQueryCell.cell(from: .date(date)), .text("2026-03-04 23:05:06.000"))
    }

    // MARK: - Guards

    func testOnlyReadingActionsAreAuthorized() {
        XCTAssertEqual(DataQueryGuards.authorization(for: SQLITE_SELECT), SQLITE_OK)
        XCTAssertEqual(DataQueryGuards.authorization(for: SQLITE_READ), SQLITE_OK)
        for write in [SQLITE_INSERT, SQLITE_UPDATE, SQLITE_DELETE, SQLITE_CREATE_TABLE, SQLITE_ATTACH, SQLITE_PRAGMA, SQLITE_TRANSACTION] {
            XCTAssertEqual(DataQueryGuards.authorization(for: write), SQLITE_DENY, "action \(write)")
        }
    }

    func testWritesAndSecondStatementsAreRefused() throws {
        let connection = try DataQueryConnection.open(tables: [])
        for write in ["CREATE TABLE t(x)", "PRAGMA writable_schema = 1", "ATTACH DATABASE ':memory:' AS other", "BEGIN"] {
            XCTAssertThrowsError(try connection.run(write), write)
        }
        XCTAssertThrowsError(try connection.run("SELECT 1; COMMIT; SELECT 2")) { error in
            XCTAssertEqual(error as? DataQueryError, .notOneStatement)
        }
        XCTAssertEqual(try connection.run("SELECT 1 AS one;").rows, [[.integer(1)]], "a trailing semicolon is one statement")
    }

    func testAddedFunctionsComputeInTheDatabase() throws {
        let connection = try DataQueryConnection.open(tables: [])
        let values = "(VALUES (1, 0), (3, 1), (5, 2), (100, 3))"
        let result = try connection.run(
            "SELECT median(column1), stdev(column1), percentile(column1, 50), regr_slope(column1, column2) FROM \(values) WHERE column1 < 100"
        )
        XCTAssertEqual(result.rows, [[.real(3), .real(2), .real(3), .real(2)]])
        XCTAssertEqual(try connection.run("SELECT median(x) FROM (SELECT 1 AS x WHERE 0)").rows, [[.null]], "no rows is NULL")
    }

    func testResultsStopAtTheRowLimit() throws {
        let connection = try DataQueryConnection.open(tables: [])
        let count = DataQueryConnection.rowLimit + 100
        let result = try connection.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(count)) SELECT i FROM n")
        XCTAssertEqual(result.rows.count, DataQueryConnection.rowLimit)
        XCTAssertTrue(result.truncated)
    }

    func testAQueryPastItsTimeLimitStops() throws {
        let connection = try DataQueryConnection.open(tables: [], timeLimit: 0.05)
        let endless = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM (SELECT i FROM n LIMIT 1000000000)"
        XCTAssertThrowsError(try connection.run(endless)) { error in
            XCTAssertEqual(error as? DataQueryError, .timedOut)
        }
    }

    // MARK: - Scan limits

    func testDayAndSessionLimitsArePassedToTheScan() {
        let offers = [
            DataQueryIndexPlan.Offer(column: DataQueryTable.dayColumn, operation: SQLITE_INDEX_CONSTRAINT_LE, isUsable: true),
            DataQueryIndexPlan.Offer(column: DataQueryTable.dayColumn, operation: SQLITE_INDEX_CONSTRAINT_GE, isUsable: true),
            DataQueryIndexPlan.Offer(column: 5, operation: SQLITE_INDEX_CONSTRAINT_EQ, isUsable: true),
            DataQueryIndexPlan.Offer(column: 0, operation: SQLITE_INDEX_CONSTRAINT_EQ, isUsable: false)
        ]
        let chosen = DataQueryIndexPlan.plan(offers)
        XCTAssertEqual(chosen.map(\.offer), [1, 0], "first day, then last day; other columns and unusable offers are left to SQLite")
        let bits = chosen.reduce(Int32(0)) { $0 | $1.bit }
        let range = DataQueryIndexPlan.range(idxNum: bits, arguments: ["2026-04-01", "2026-04-30"])
        XCTAssertEqual(range, DataQueryDayRange(firstDay: "2026-04-01", lastDay: "2026-04-30", sessionId: nil))
        XCTAssertTrue(range.contains(day: "2026-04-15", sessionId: "any"))
        XCTAssertFalse(range.contains(day: "2026-05-01", sessionId: "any"))
        let numberLimit = DataQueryIndexPlan.range(idxNum: DataQueryIndexPlan.firstDayBit, arguments: [nil])
        XCTAssertTrue(numberLimit.contains(day: "2026-05-01", sessionId: "any"), "a number is no limit: SQLite orders text above numbers")
    }

    func testOnlyTheTablesAQueryNamesArePrepared() {
        let named = DataQueryRun.tablesNamed(in: "SELECT n.day FROM nights n JOIN workout_samples s ON s.day = n.day").map(\.name)
        XCTAssertEqual(named, ["nights", "workout_samples"])
    }

    // MARK: - End to end

    func testEveryNightAndEveryBeatAnswerOneQuery() async throws {
        let router = try makeRouter()
        let nights = try await query(router, "SELECT day, rmssd_ms FROM nights WHERE session_type = 'overnight' ORDER BY day")
        XCTAssertEqual(texts(nights, "day"), [day(10), day(11), day(13)], "each night under the day its midpoint falls in")
        XCTAssertEqual(numbers(nights, "rmssd_ms"), [40, 44, 48])

        let beats = try await query(router, "SELECT day, count(*) AS n, avg(rr_ms) AS mean_rr FROM beats GROUP BY day ORDER BY day")
        XCTAssertEqual(numbers(beats, "n"), [3, 3, 3])
        XCTAssertEqual(numbers(beats, "mean_rr"), [1_000, 1_000, 1_000])

        let oneNight = try await query(router, "SELECT count(*) AS n FROM beats WHERE day = '\(day(11))'")
        XCTAssertEqual(numbers(oneNight, "n"), [3])

        let line = try await query(router, "SELECT regr_slope(rmssd_ms, julianday(day)) AS per_day FROM nights WHERE session_type = 'overnight'")
        // x = 0, 1, 3 days; y = 40, 44, 48: 2.571 per day.
        XCTAssertEqual(try XCTUnwrap(numbers(line, "per_day").first), 2.571, accuracy: 0.001)
    }

    func testAWriteThroughTheToolComesBackAsAnErrorToFix() async throws {
        let value = try await makeRouter().resolveTool(name: "data_query", argsJSON: #"{"sql":"DELETE FROM nights"}"#)
        guard case let .missing(reason, detail) = value else { return XCTFail("a write gave \(value)") }
        XCTAssertEqual(reason, .invalidParameter)
        XCTAssertTrue(detail?.contains("SQL error") == true, detail ?? "")
    }

    func testAppleIsNotGivenTheQueryTool() {
        XCTAssertTrue(CompactToolRouter.cloudOnlyToolNames.contains("data_query"))
        XCTAssertTrue(CompactToolRouter.allowedActionNames.contains("data_query"))
    }

    // MARK: - Fixtures

    /// February of last year, read by its own dates.
    private let year = Calendar.current.component(.year, from: Date()) - 1

    private func day(_ dayOfMonth: Int) -> String {
        String(format: "%04d-02-%02d", year, dayOfMonth)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DataQueryTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that archived nothing leaves no directory to remove.
            }
        }
        return directory
    }

    /// Nights starting at 23:00 on Feb 9, 10 and 12, filed under the 10th,
    /// 11th and 13th, each with three one-second beats.
    private func makeRouter() throws -> CompactToolRouter {
        let archive = SessionArchive(directory: temporaryDirectory())
        for (startDay, rmssd) in [(9, 40.0), (10, 44.0), (12, 48.0)] {
            _ = try archive.archive(night(startDay: startDay, rmssd: rmssd), skipSameNightMerge: true)
        }
        let registry = AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(.current))
        return CompactToolRouter(registry: registry)
    }

    private func night(startDay: Int, rmssd: Double) -> HRVSession {
        let start = Calendar.current.date(from: DateComponents(year: year, month: 2, day: startDay, hour: 23)) ?? Date()
        var session = HRVSession(startDate: start, tags: [], sessionType: .overnight)
        session.endDate = start.addingTimeInterval(8 * 3600)
        session.state = .complete
        session.hrvDataQuality = .good
        session.recoveryScore = 70
        session.rrSeries = RRSeries(points: (0 ..< 3).map { RRPoint(t_ms: Int64($0) * 1_000, rr_ms: 1_000) }, sessionId: session.id, startDate: start)
        session.analysisResult = analysis(at: start, rmssd: rmssd)
        return session
    }

    private func analysis(at date: Date, rmssd: Double) -> HRVAnalysisResult {
        HRVAnalysisResult(
            windowStart: 0, windowEnd: 3,
            timeDomain: TimeDomainMetrics(meanRR: 1_000, sdnn: 55, rmssd: rmssd, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: 12),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(
                sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: 0.8, dfaAlpha1R2: 0.95
            ),
            ansMetrics: nil, artifactPercentage: 1, cleanBeatCount: 3, analysisDate: date
        )
    }

    private func query(_ router: CompactToolRouter, _ sql: String) async throws -> [[String: FactValue]] {
        let data = try JSONSerialization.data(withJSONObject: ["sql": sql])
        let value = await router.resolveTool(name: "data_query", argsJSON: String(data: data, encoding: .utf8) ?? "{}")
        guard case let .record(fields) = value, case let .list(rows)? = fields["rows"] else {
            XCTFail("\(sql) gave \(value)")
            return []
        }
        return rows.compactMap { row in
            guard case let .record(cells) = row else { return nil }
            return cells
        }
    }

    private func texts(_ rows: [[String: FactValue]], _ column: String) -> [String] {
        rows.compactMap { row in
            guard case let .string(text)? = row[column] else { return nil }
            return text
        }
    }

    private func numbers(_ rows: [[String: FactValue]], _ column: String) -> [Double] {
        rows.compactMap { row in
            switch row[column] {
            case let .integer(number)?: Double(number)
            case let .double(number)?: number
            default: nil
            }
        }
    }
}
