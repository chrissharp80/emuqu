import Foundation

// `data_query`: one read-only SQL SELECT over everything the app has
// recorded (every night, workout, beat and workout sample), answered by
// SQLite on the phone. It is the tool for any question the other tools did
// not shape an answer for: the database does the arithmetic, and the model
// writes the question. The connection, its guards and its tables are in
// DataQueryConnection, DataQueryModule, DataQueryVirtualTable and
// DataQueryTables.
//
// An action and not a read entry, like `web.search`: it takes a free-form
// argument, which the read entries' dotted-key parameter cannot carry
// (SQL holds dots and brackets). It changes nothing (`.readOnly`).
struct DataQueryNamespace: FactNamespaceResolver {
    let namespace = "data"
    let archive: FactArchive
    let settings: @Sendable () -> UserSettings

    var entries: [FactEntry] {
        [
            .actionAsync(
                key: "data.query",
                description: Self.queryDescription,
                parameters: [ActionParam("sql", "One SQLite SELECT statement over the tables named in the description.")],
                writes: .readOnly
            ) { args in await runQuery(args) }
        ]
    }

    @MainActor
    private func runQuery(_ args: [String: String]) async -> FactValue {
        guard let sql = args["sql"]?.trimmingCharacters(in: .whitespacesAndNewlines), !sql.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "data_query requires 'sql', one SELECT statement")
        }
        let snapshot = settings()
        let querySettings = DataQuerySettings(
            ageOnNight: { [archive, settings] in archive.ageOnNight(of: $0, settings: settings()) }, typicalSleepHours: snapshot.typicalSleepHours, ftp: .current(snapshot)
        )
        let prepared = DataQueryRun.preparedRows(for: DataQueryRun.tablesNamed(in: sql), archive: archive, settings: querySettings)
        let archive = archive
        // Off the main actor: a scan of every beat reads and decrypts every
        // recording, which takes seconds on a long history.
        let outcome = await Task.detached(priority: .userInitiated) {
            DataQueryRun.execute(sql, prepared: prepared, archive: archive)
        }.value
        return DataQueryRun.factValue(outcome)
    }
}

// MARK: - Running a query

/// What one query came to: its rows and how many recordings could not be read.
struct DataQueryOutcome: Sendable {
    let result: Result<DataQueryResult, DataQueryError>
    let unreadableRecordings: Int
}

enum DataQueryRun {
    /// The tables a query names, by whole word, so only those are prepared.
    static func tablesNamed(in sql: String) -> [DataQueryTable] {
        let words = Set(sql.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))
        return DataQueryTable.all.filter { words.contains($0.name) }
    }

    /// The rows of each prepared table the query names, from the record
    /// builders Flo's other tools use, on the main actor they are isolated to.
    @MainActor
    static func preparedRows(for tables: [DataQueryTable], archive: FactArchive, settings: DataQuerySettings) -> [String: [[DataQueryCell]]] {
        tables.reduce(into: [:]) { rows, table in
            guard case let .prepared(build) = table.source else { return }
            let sessions = archive.entries
                .filter { table.sessionTypes.contains($0.sessionType) }
                .sorted { $0.date < $1.date }
                .compactMap { archive.retrieveLightweightOrLog($0.sessionId) }
            rows[table.name] = sessions.flatMap { build($0, settings) }
        }
    }

    /// Opens a connection over every table and runs `sql` on it. Runs off
    /// the main actor: a scan of every beat reads every recording.
    static func execute(_ sql: String, prepared: [String: [[DataQueryCell]]], archive: FactArchive) -> DataQueryOutcome {
        let tables = DataQueryTable.all.map { DataQueryTableBox(definition: $0, preparedRows: prepared[$0.name] ?? [], archive: archive) }
        let result: Result<DataQueryResult, DataQueryError>
        do throws(DataQueryError) {
            result = .success(try DataQueryConnection.open(tables: tables).run(sql))
        } catch {
            result = .failure(error)
        }
        return DataQueryOutcome(result: result, unreadableRecordings: tables.reduce(0) { $0 + $1.unreadableCount })
    }

    /// The outcome as the tool's answer: columns, one record per row, the
    /// row count and whether more rows matched; or why the query failed, in
    /// words the model can fix the query from.
    static func factValue(_ outcome: DataQueryOutcome) -> FactValue {
        switch outcome.result {
        case let .success(result):
            var fields: [String: FactValue] = [
                "columns": .list(result.columns.map(FactValue.string)),
                "rows": .list(result.rows.map { rowRecord($0, columns: result.columns) }),
                "row_count": .integer(result.rows.count),
                "truncated": .boolean(result.truncated)
            ]
            if outcome.unreadableRecordings > 0 { fields["unreadable_recordings"] = .integer(outcome.unreadableRecordings) }
            return .record(fields)
        case let .failure(error):
            return failure(error)
        }
    }

    private static func rowRecord(_ row: [DataQueryCell], columns: [String]) -> FactValue {
        .record(Dictionary(zip(columns, row.map(\.factValue)), uniquingKeysWith: { first, _ in first }))
    }

    private static func failure(_ error: DataQueryError) -> FactValue {
        switch error {
        case let .invalidQuery(message), let .failed(message):
            .missing(reason: .invalidParameter, detail: "SQL error: \(message). Only one SELECT is allowed; fix the query and call data_query again.")
        case .notOneStatement:
            .missing(reason: .invalidParameter, detail: "send exactly one SELECT statement")
        case .timedOut:
            .missing(reason: .tooMuchData, detail: "the query ran past \(Int(DataQueryConnection.defaultTimeLimit)) s; limit beats or workout_samples by day or session_id")
        case let .openFailed(message), let .setupFailed(message):
            .missing(reason: .internalError, detail: "the data connection could not start: \(message)")
        }
    }
}

// MARK: - Description

extension DataQueryNamespace {
    /// What the model reads: what the tool is for, every table and column
    /// (from `DataQueryTable.all`, so it cannot drift from the tables), and
    /// the rules a correct query follows.
    static var queryDescription: String {
        let tables = DataQueryTable.all.map { "\($0.name)(\($0.columns.joined(separator: ", ")))" }.joined(separator: "; ")
        return queryPurpose + " Tables: " + tables + ". " + queryRules
    }

    private static let queryPurpose = """
        Runs ONE read-only SQLite SELECT over everything the app has recorded and returns the result rows. Use it for any question about \
        the user's own data that needs many nights, workouts or beats at once, or a shape no other tool returns: monthly or weekly averages, \
        every night in a period, samples from each month, rolling averages, comparisons, counts, trend lines, the beats of one night, \
        heart rate through a workout. The database computes every number: never do the arithmetic yourself.
        """

    private static let queryRules = """
        Rules. `day` (yyyy-MM-dd) is the local day a recording is filed under: an overnight under the day its midpoint falls in, so the night \
        of Monday into Tuesday is day = Tuesday, the same day every screen shows; a workout under the day it started. session_type is \
        'overnight', 'nap', 'quick' or 'workout'; for nights filter session_type = 'overnight'. nights.reliable = 1 keeps the nights whose HRV \
        the app trusts, the ones its trends use. Times are local text 'yyyy-MM-dd HH:MM:SS.SSS', so date(), strftime() and julianday() work on \
        them. nights.tags is a JSON array: use json_each. HRV is log-normal: the recovery score's baseline averages it as \
        exp(avg(ln(rmssd_ms))); a plain avg(rmssd_ms) is the arithmetic mean other tools report; say which one you give. Added functions: \
        median(x), stdev(x), percentile(x, p) with p 0–100, regr_slope(y, x), regr_intercept(y, x), regr_r2(y, x); for a line over time use \
        x = julianday(day), so the slope is per day (×7 per week). Window functions work (avg(x) OVER (ORDER BY day ROWS 6 PRECEDING)). \
        beats holds every recorded beat (a night has thousands) and workout_samples every recorded second: filter them by day or session_id, \
        and aggregate in SQL rather than returning raw beats. A result returns at most \(DataQueryConnection.rowLimit) rows (truncated says \
        when more matched): group, sample or limit. An error comes back as text: fix the query and call again.
        """
}
