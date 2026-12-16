import Foundation
import SQLite3

/// The recordings a scan is limited to: by the local day they are filed
/// under and by session id. SQLite hands the limits down from the query's
/// WHERE clause (`DataQueryIndexPlan`) and checks every row against the
/// WHERE clause again, so these only decide which recordings are read.
struct DataQueryDayRange: Equatable {
    var firstDay: String?
    var lastDay: String?
    var sessionId: String?

    func contains(day: String, sessionId id: String) -> Bool {
        if let firstDay, day < firstDay { return false }
        if let lastDay, day > lastDay { return false }
        return sessionId.map { $0.caseInsensitiveCompare(id) == .orderedSame } ?? true
    }
}

/// One table as a connection holds it: the definition, its rows when they
/// were prepared before the query, and the archive a streamed table reads.
final class DataQueryTableBox {
    let definition: DataQueryTable
    private let preparedRows: [[DataQueryCell]]
    private let archive: SessionArchive
    /// Recordings a scan could not read; the result reports the count.
    private(set) var unreadableCount = 0

    init(definition: DataQueryTable, preparedRows: [[DataQueryCell]], archive: SessionArchive) {
        self.definition = definition
        self.preparedRows = preparedRows
        self.archive = archive
    }

    /// `CREATE TABLE` text SQLite reads the columns from.
    var declaration: String {
        "CREATE TABLE x(" + definition.columns.map { "\"\($0)\"" }.joined(separator: ", ") + ")"
    }

    /// The rows inside `range`, a recording's worth at a time.
    func batches(in range: DataQueryDayRange) -> AnyIterator<[[DataQueryCell]]> {
        switch definition.source {
        case .prepared:
            let rows = preparedRows.filter { range.contains(day: Self.text($0, DataQueryTable.dayColumn), sessionId: Self.text($0, 0)) }
            return AnyIterator([rows].makeIterator())
        case let .streamed(readsBeats, rows):
            var pending = recordings(in: range).makeIterator()
            return AnyIterator { self.nextBatch(from: &pending, readsBeats: readsBeats, rows: rows) }
        }
    }

    private func recordings(in range: DataQueryDayRange) -> [UUID] {
        archive.store.entries
            .filter { definition.sessionTypes.contains($0.sessionType) }
            .filter { range.contains(day: DataQueryTable.filedDay(start: $0.date, end: $0.endDate, type: $0.sessionType), sessionId: $0.sessionId.uuidString) }
            .sorted { $0.date < $1.date }
            .map(\.sessionId)
    }

    /// The next recording's rows; nil once every recording is read.
    private func nextBatch(
        from pending: inout IndexingIterator<[UUID]>, readsBeats: Bool, rows: (HRVSession) -> [[DataQueryCell]]
    ) -> [[DataQueryCell]]? {
        guard let id = pending.next() else { return nil }
        guard let session = readsBeats ? archive.retrieveOrLog(id) : archive.retrieveLightweightOrLog(id) else {
            unreadableCount += 1
            return []
        }
        return rows(session)
    }

    private static func text(_ row: [DataQueryCell], _ index: Int) -> String {
        guard index < row.count, case let .text(text) = row[index] else { return "" }
        return text
    }
}

/// One scan of one table: the rows of the recording being read and where
/// in them the scan is.
final class DataQueryCursor {
    private let table: DataQueryTableBox
    private var batches = AnyIterator<[[DataQueryCell]]> { nil }
    private var rows: [[DataQueryCell]] = []
    private var index = 0
    private(set) var rowid: Int64 = 0

    init(table: DataQueryTableBox) {
        self.table = table
    }

    var isAtEnd: Bool { index >= rows.count }

    func start(_ range: DataQueryDayRange) {
        batches = table.batches(in: range)
        rows = []
        index = 0
        rowid = 0
        loadNextBatchWhileEmpty()
    }

    func advance() {
        index += 1
        rowid += 1
        if index >= rows.count { loadNextBatchWhileEmpty() }
    }

    func cell(at column: Int) -> DataQueryCell {
        guard !isAtEnd, column < rows[index].count else { return .null }
        return rows[index][column]
    }

    /// Reads recordings until one has rows or none are left.
    private func loadNextBatchWhileEmpty() {
        index = 0
        rows = []
        while rows.isEmpty, let next = batches.next() {
            rows = next
        }
    }
}

/// Which WHERE-clause limits on `day` and `session_id` a scan takes over.
/// `idxNum` bits say which arguments `xFilter` receives, in this order.
enum DataQueryIndexPlan {
    static let firstDayBit: Int32 = 1
    static let lastDayBit: Int32 = 2
    static let sessionBit: Int32 = 4
    /// `day = value`: one argument that is both the first and the last day.
    static let exactDayBit: Int32 = 8

    /// A limit on a column, as SQLite offers it to `xBestIndex`.
    struct Offer: Equatable {
        let column: Int
        let operation: Int32
        let isUsable: Bool
    }

    /// The bit each usable offer fills, one offer per bit, by offer index.
    static func plan(_ offers: [Offer]) -> [(offer: Int, bit: Int32)] {
        var taken: Int32 = 0
        var chosen: [(offer: Int, bit: Int32)] = []
        for (index, offer) in offers.enumerated() where offer.isUsable {
            guard let bit = bit(for: offer), taken & bit == 0, !(bit != exactDayBit && taken & exactDayBit != 0) else { continue }
            taken |= bit
            chosen.append((index, bit))
        }
        return chosen.sorted { $0.bit < $1.bit }
    }

    /// The scan's limits from `idxNum` and the arguments in bit order. An
    /// argument that is not text (nil) sets no limit.
    static func range(idxNum: Int32, arguments: [String?]) -> DataQueryDayRange {
        var range = DataQueryDayRange()
        var remaining = arguments.makeIterator()
        if idxNum & firstDayBit != 0 { range.firstDay = remaining.next() ?? nil }
        if idxNum & lastDayBit != 0 { range.lastDay = remaining.next() ?? nil }
        if idxNum & sessionBit != 0 { range.sessionId = remaining.next() ?? nil }
        if idxNum & exactDayBit != 0, let day = remaining.next() ?? nil { range.firstDay = day; range.lastDay = day }
        return range
    }

    private static func bit(for offer: Offer) -> Int32? {
        if offer.column == 0 { return offer.operation == SQLITE_INDEX_CONSTRAINT_EQ ? sessionBit : nil }
        guard offer.column == DataQueryTable.dayColumn else { return nil }
        switch offer.operation {
        case SQLITE_INDEX_CONSTRAINT_EQ: return exactDayBit
        case SQLITE_INDEX_CONSTRAINT_GT, SQLITE_INDEX_CONSTRAINT_GE: return firstDayBit
        case SQLITE_INDEX_CONSTRAINT_LT, SQLITE_INDEX_CONSTRAINT_LE: return lastDayBit
        default: return nil
        }
    }
}
