import Foundation
import SQLite3

/// The values one group of an aggregate collects: the first argument's
/// numbers, the second's (a regression's x), and a percentile's percent.
final class DataQueryAccumulator {
    var first: [Double] = []
    var second: [Double] = []
    var percent: Double?
}

/// The aggregates `data_query` adds to SQLite (`DataQueryMath`), and handing
/// a value back to SQLite.
enum DataQueryAggregates {
    /// One added aggregate: its SQL name, how many arguments it takes, and
    /// its value for a group. The raw value is the function's user data, so
    /// it starts at 1 (a zero pointer would read as none).
    enum Function: Int, CaseIterable {
        case median = 1
        case stdev
        case percentile
        case regrSlope
        case regrIntercept
        case regrR2

        var sqlName: String {
            switch self {
            case .median: "median"
            case .stdev: "stdev"
            case .percentile: "percentile"
            case .regrSlope: "regr_slope"
            case .regrIntercept: "regr_intercept"
            case .regrR2: "regr_r2"
            }
        }

        var argumentCount: Int32 {
            self == .median || self == .stdev ? 1 : 2
        }

        /// The group's value; nil (SQL NULL) when there is too little to compute it.
        func value(of group: DataQueryAccumulator) -> Double? {
            switch self {
            case .median: DataQueryMath.median(group.first)
            case .stdev: DataQueryMath.sampleStandardDeviation(group.first)
            case .percentile: group.percent.flatMap { DataQueryMath.percentile(group.first, at: $0) }
            case .regrSlope: DataQueryMath.line(x: group.second, y: group.first)?.slope
            case .regrIntercept: DataQueryMath.line(x: group.second, y: group.first)?.intercept
            case .regrR2: DataQueryMath.line(x: group.second, y: group.first)?.rSquared
            }
        }
    }

    /// SQLite's "copy the text now" destructor (`SQLITE_TRANSIENT`), which the
    /// C header defines as a cast of -1 that Swift does not import.
    static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    static func register(on database: OpaquePointer) throws(DataQueryError) {
        for function in Function.allCases {
            let status = sqlite3_create_function_v2(
                database, function.sqlName, function.argumentCount, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
                UnsafeMutableRawPointer(bitPattern: function.rawValue),
                nil,
                { context, count, arguments in DataQueryAggregates.step(context, count: count, arguments: arguments) },
                { context in DataQueryAggregates.finish(context) },
                nil
            )
            guard status == SQLITE_OK else { throw .setupFailed("function \(function.sqlName): \(String(cString: sqlite3_errmsg(database)))") }
        }
    }

    static func setResult(_ cell: DataQueryCell, on context: OpaquePointer?) {
        switch cell {
        case .null: sqlite3_result_null(context)
        case let .integer(number): sqlite3_result_int64(context, number)
        case let .real(number): sqlite3_result_double(context, number)
        case let .text(text): sqlite3_result_text(context, text, -1, transient)
        }
    }

    // MARK: - Steps

    /// Adds one row to the group. A row with a NULL argument is skipped, as
    /// SQLite's own aggregates skip NULLs.
    private static func step(_ context: OpaquePointer?, count: Int32, arguments: UnsafeMutablePointer<OpaquePointer?>?) {
        guard let arguments, let group = accumulator(context, create: true) else { return }
        let values = (0 ..< Int(count)).map { arguments[$0] }
        guard values.allSatisfy({ sqlite3_value_type($0) != SQLITE_NULL }) else { return }
        group.first.append(sqlite3_value_double(values[0]))
        guard values.count > 1 else { return }
        if function(context) == .percentile {
            group.percent = sqlite3_value_double(values[1])
        } else {
            group.second.append(sqlite3_value_double(values[1]))
        }
    }

    /// The group's result, then the group's memory released.
    private static func finish(_ context: OpaquePointer?) {
        guard let group = accumulator(context, create: false), let function = function(context) else {
            sqlite3_result_null(context)
            return
        }
        setResult(function.value(of: group).map(DataQueryCell.real) ?? .null, on: context)
        releaseAccumulator(context)
    }

    private static func function(_ context: OpaquePointer?) -> Function? {
        sqlite3_user_data(context).flatMap { Function(rawValue: Int(bitPattern: $0)) }
    }

    // MARK: - Group memory

    /// The group's accumulator, kept in SQLite's per-group memory as a
    /// retained pointer; nil when the group has no rows yet and `create` is false.
    private static func accumulator(_ context: OpaquePointer?, create: Bool) -> DataQueryAccumulator? {
        guard let slot = groupSlot(context, create: create) else { return nil }
        if let existing = slot.pointee {
            return Unmanaged<DataQueryAccumulator>.fromOpaque(existing).takeUnretainedValue()
        }
        guard create else { return nil }
        let fresh = DataQueryAccumulator()
        slot.pointee = Unmanaged.passRetained(fresh).toOpaque()
        return fresh
    }

    private static func releaseAccumulator(_ context: OpaquePointer?) {
        guard let slot = groupSlot(context, create: false), let existing = slot.pointee else { return }
        Unmanaged<DataQueryAccumulator>.fromOpaque(existing).release()
        slot.pointee = nil
    }

    /// SQLite's per-group memory, sized for one pointer; asking with size 0
    /// returns it only once it exists.
    private static func groupSlot(_ context: OpaquePointer?, create: Bool) -> UnsafeMutablePointer<UnsafeMutableRawPointer?>? {
        let size = create ? Int32(MemoryLayout<UnsafeMutableRawPointer?>.stride) : 0
        return sqlite3_aggregate_context(context, size)?.bindMemory(to: UnsafeMutableRawPointer?.self, capacity: 1)
    }
}
