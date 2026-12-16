import Foundation
import SQLite3

/// Why a `data_query` did not return rows.
enum DataQueryError: Error, Equatable {
    /// SQLite could not open its in-memory connection.
    case openFailed(String)
    /// A table or function could not be set up.
    case setupFailed(String)
    /// The SQL did not compile, or asked for something other than reading
    /// ("not authorized"); SQLite's message says which.
    case invalidQuery(String)
    /// More than one statement, or none.
    case notOneStatement
    /// The query ran past its time limit.
    case timedOut
    /// The query failed while running.
    case failed(String)
}

/// What a query returned: its column names and rows, at most `rowLimit` of
/// them; `truncated` says more rows matched.
struct DataQueryResult: Equatable, Sendable {
    let columns: [String]
    let rows: [[DataQueryCell]]
    let truncated: Bool
}

/// The SQLite connection one `data_query` runs on: in memory, holding no
/// data of its own, reading the app's recordings through virtual tables
/// (`DataQueryVirtualTable`).
///
/// It only reads. The authorizer (`sqlite3_set_authorizer`) refuses every
/// action but SELECT, reading a column, calling a function and a recursive
/// CTE while each statement compiles, so a write never reaches the engine;
/// one statement runs per call, so a stacked `COMMIT;` or `DROP` cannot ride
/// along; a progress handler stops a query at its time limit.
final class DataQueryConnection {
    /// Rows returned at most; more set `truncated`.
    static let rowLimit = 500
    /// Seconds a query may run.
    static let defaultTimeLimit: TimeInterval = 20
    /// SQLite virtual-machine steps between time checks.
    private static let progressStepInterval: Int32 = 10_000

    private let database: OpaquePointer
    private let tables: [DataQueryTableBox]
    private let module: UnsafeMutablePointer<sqlite3_module>
    /// When the running query must stop, in `DispatchTime` uptime nanoseconds.
    private let deadline: UnsafeMutablePointer<UInt64>
    private let timeLimit: TimeInterval

    /// A connection with `tables` registered and every guard in place.
    static func open(tables: [DataQueryTableBox], timeLimit: TimeInterval = defaultTimeLimit) throws(DataQueryError) -> DataQueryConnection {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(":memory:", &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
            sqlite3_close_v2(handle)
            throw .openFailed(message)
        }
        let connection = DataQueryConnection(database: handle, tables: tables, timeLimit: timeLimit)
        try connection.configure()
        return connection
    }

    private init(database: OpaquePointer, tables: [DataQueryTableBox], timeLimit: TimeInterval) {
        self.database = database
        self.tables = tables
        self.timeLimit = timeLimit
        module = UnsafeMutablePointer<sqlite3_module>.allocate(capacity: 1)
        module.initialize(to: DataQueryVirtualTable.module())
        deadline = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        deadline.initialize(to: .max)
    }

    deinit {
        sqlite3_close_v2(database)
        module.deallocate()
        deadline.deallocate()
    }

    /// Runs one SELECT and returns its rows.
    func run(_ sql: String) throws(DataQueryError) -> DataQueryResult {
        let statement = try prepareOneStatement(sql)
        defer { sqlite3_finalize(statement) }
        deadline.pointee = DispatchTime.now().uptimeNanoseconds + UInt64(timeLimit * Double(NSEC_PER_SEC))
        defer { deadline.pointee = .max }
        return try collectRows(statement)
    }

    // MARK: - Setup

    /// Tables and functions first, connected once each, then the guards:
    /// the authorizer would refuse the table declarations themselves.
    private func configure() throws(DataQueryError) {
        try registerTables()
        try DataQueryAggregates.register(on: database)
        try connectTables()
        sqlite3_set_authorizer(database, { _, action, _, _, _, _ in DataQueryGuards.authorization(for: action) }, nil)
        sqlite3_progress_handler(
            database, Self.progressStepInterval,
            { deadline in DataQueryGuards.shouldStop(deadline: deadline) ? 1 : 0 }, UnsafeMutableRawPointer(deadline)
        )
    }

    private func registerTables() throws(DataQueryError) {
        for table in tables {
            let aux = Unmanaged.passUnretained(table).toOpaque()
            guard sqlite3_create_module_v2(database, table.definition.name, module, aux, nil) == SQLITE_OK else {
                throw .setupFailed("table \(table.definition.name): \(errorMessage())")
            }
        }
    }

    /// Each table is eponymous (its module name is its table name) and is
    /// connected on first use; compiling a query that names it connects it.
    private func connectTables() throws(DataQueryError) {
        for table in tables {
            var statement: OpaquePointer?
            let status = sqlite3_prepare_v2(database, "SELECT * FROM \"\(table.definition.name)\" LIMIT 0", -1, &statement, nil)
            sqlite3_finalize(statement)
            guard status == SQLITE_OK else { throw .setupFailed("table \(table.definition.name): \(errorMessage())") }
        }
    }

    // MARK: - Running

    private func prepareOneStatement(_ sql: String) throws(DataQueryError) -> OpaquePointer {
        var statement: OpaquePointer?
        var rest = ""
        let status = sql.withCString { text in
            var tail: UnsafePointer<CChar>?
            let status = sqlite3_prepare_v2(database, text, -1, &statement, &tail)
            rest = tail.map { String(cString: $0) } ?? ""
            return status
        }
        guard status == SQLITE_OK else { throw .invalidQuery(errorMessage()) }
        guard let statement else { throw .notOneStatement }
        guard DataQueryGuards.isOnlyTerminators(rest) else {
            sqlite3_finalize(statement)
            throw .notOneStatement
        }
        return statement
    }

    private func collectRows(_ statement: OpaquePointer) throws(DataQueryError) -> DataQueryResult {
        let columns = (0 ..< sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        var rows: [[DataQueryCell]] = []
        while try stepHasRow(statement) {
            guard rows.count < Self.rowLimit else { return DataQueryResult(columns: columns, rows: rows, truncated: true) }
            rows.append((0 ..< Int32(columns.count)).map { Self.cell(statement, column: $0) })
        }
        return DataQueryResult(columns: columns, rows: rows, truncated: false)
    }

    /// Steps the statement: true with a row ready, false when it is done.
    private func stepHasRow(_ statement: OpaquePointer) throws(DataQueryError) -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case SQLITE_INTERRUPT: throw .timedOut
        default: throw .failed(errorMessage())
        }
    }

    private static func cell(_ statement: OpaquePointer, column: Int32) -> DataQueryCell {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER: .integer(sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT: .real(sqlite3_column_double(statement, column))
        case SQLITE_TEXT: sqlite3_column_text(statement, column).map { DataQueryCell.text(String(cString: $0)) } ?? .null
        default: .null
        }
    }

    private func errorMessage() -> String {
        String(cString: sqlite3_errmsg(database))
    }
}

/// The read-only and time guards `DataQueryConnection` installs.
enum DataQueryGuards {
    /// The only actions a statement may compile to: a SELECT, reading a
    /// column, calling a function and a recursive CTE.
    static let allowedActions: Set<Int32> = [SQLITE_SELECT, SQLITE_READ, SQLITE_FUNCTION, SQLITE_RECURSIVE]

    /// The authorizer's answer for `action`: allowed for `allowedActions`,
    /// denied for everything else.
    static func authorization(for action: Int32) -> Int32 {
        allowedActions.contains(action) ? SQLITE_OK : SQLITE_DENY
    }

    /// Whether the deadline `deadline` points at (`DispatchTime` uptime
    /// nanoseconds) has passed, which makes the progress handler stop the query.
    static func shouldStop(deadline: UnsafeMutableRawPointer?) -> Bool {
        guard let deadline else { return false }
        return DispatchTime.now().uptimeNanoseconds > deadline.load(as: UInt64.self)
    }

    /// Whether the SQL after the first statement is only spaces, line
    /// breaks and semicolons.
    static func isOnlyTerminators(_ rest: String) -> Bool {
        rest.allSatisfy { $0.isWhitespace || $0 == ";" }
    }
}
