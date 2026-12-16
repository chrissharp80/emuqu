import Foundation
import SQLite3

/// The SQLite virtual-table module behind every `data_query` table: the
/// callbacks SQLite makes to declare a table, plan a scan, and step through
/// its rows (sqlite.org/vtab.html). Each table is eponymous-only (no
/// `xCreate`): its module name is its table name and no `CREATE VIRTUAL
/// TABLE` is needed or allowed. Tables are read-only (no `xUpdate`).
///
/// SQLite's `sqlite3_vtab` and `sqlite3_vtab_cursor` are allocated with one
/// pointer after them: the `DataQueryTableBox` (not retained; the connection
/// owns it) or the `DataQueryCursor` (retained until `xClose`).
enum DataQueryVirtualTable {
    static func module() -> sqlite3_module {
        var module = sqlite3_module()
        module.iVersion = 1
        module.xConnect = { database, aux, _, _, table, _ in DataQueryVirtualTable.connect(database, aux: aux, into: table) }
        module.xBestIndex = { _, info in DataQueryVirtualTable.bestIndex(info) }
        module.xDisconnect = { table in DataQueryVirtualTable.disconnect(table) }
        module.xOpen = { table, cursor in DataQueryVirtualTable.open(table, into: cursor) }
        module.xClose = { cursor in DataQueryVirtualTable.close(cursor) }
        module.xFilter = { cursor, idxNum, _, count, arguments in
            DataQueryVirtualTable.filter(cursor, idxNum: idxNum, arguments: DataQueryVirtualTable.texts(count, arguments))
        }
        module.xNext = { cursor in DataQueryVirtualTable.next(cursor) }
        module.xEof = { cursor in DataQueryVirtualTable.isAtEnd(cursor) ? 1 : 0 }
        module.xColumn = { cursor, context, column in DataQueryVirtualTable.column(cursor, context: context, column: column) }
        module.xRowid = { cursor, rowid in DataQueryVirtualTable.rowid(cursor, into: rowid) }
        return module
    }

    // MARK: - Table

    private static func connect(
        _ database: OpaquePointer?, aux: UnsafeMutableRawPointer?, into table: UnsafeMutablePointer<UnsafeMutablePointer<sqlite3_vtab>?>?
    ) -> Int32 {
        guard let database, let aux, let table else { return SQLITE_ERROR }
        let box = Unmanaged<DataQueryTableBox>.fromOpaque(aux).takeUnretainedValue()
        let status = sqlite3_declare_vtab(database, box.declaration)
        guard status == SQLITE_OK else { return status }
        table.pointee = allocate(header: MemoryLayout<sqlite3_vtab>.stride, payload: aux).bindMemory(to: sqlite3_vtab.self, capacity: 1)
        return SQLITE_OK
    }

    private static func disconnect(_ table: UnsafeMutablePointer<sqlite3_vtab>?) -> Int32 {
        if let table { UnsafeMutableRawPointer(table).deallocate() }
        return SQLITE_OK
    }

    private static func bestIndex(_ info: UnsafeMutablePointer<sqlite3_index_info>?) -> Int32 {
        guard let info else { return SQLITE_ERROR }
        let offers = (0 ..< Int(info.pointee.nConstraint)).map { index in
            let constraint = info.pointee.aConstraint[index]
            return DataQueryIndexPlan.Offer(column: Int(constraint.iColumn), operation: Int32(constraint.op), isUsable: constraint.usable != 0)
        }
        let chosen = DataQueryIndexPlan.plan(offers)
        for (position, choice) in chosen.enumerated() {
            info.pointee.aConstraintUsage[choice.offer].argvIndex = Int32(position + 1)
        }
        info.pointee.idxNum = chosen.reduce(0) { $0 | $1.bit }
        info.pointee.estimatedCost = chosen.isEmpty ? 1_000_000 : 1_000
        return SQLITE_OK
    }

    // MARK: - Cursor

    private static func open(
        _ table: UnsafeMutablePointer<sqlite3_vtab>?, into cursor: UnsafeMutablePointer<UnsafeMutablePointer<sqlite3_vtab_cursor>?>?
    ) -> Int32 {
        guard let table, let cursor else { return SQLITE_ERROR }
        let box = Unmanaged<DataQueryTableBox>.fromOpaque(payload(of: UnsafeMutableRawPointer(table), header: MemoryLayout<sqlite3_vtab>.stride))
            .takeUnretainedValue()
        let scan = Unmanaged.passRetained(DataQueryCursor(table: box)).toOpaque()
        cursor.pointee = allocate(header: MemoryLayout<sqlite3_vtab_cursor>.stride, payload: scan).bindMemory(to: sqlite3_vtab_cursor.self, capacity: 1)
        return SQLITE_OK
    }

    private static func close(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?) -> Int32 {
        guard let cursor else { return SQLITE_OK }
        let raw = UnsafeMutableRawPointer(cursor)
        Unmanaged<DataQueryCursor>.fromOpaque(payload(of: raw, header: MemoryLayout<sqlite3_vtab_cursor>.stride)).release()
        raw.deallocate()
        return SQLITE_OK
    }

    private static func filter(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?, idxNum: Int32, arguments: [String?]) -> Int32 {
        guard let scan = scan(cursor) else { return SQLITE_ERROR }
        scan.start(DataQueryIndexPlan.range(idxNum: idxNum, arguments: arguments))
        return SQLITE_OK
    }

    private static func next(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?) -> Int32 {
        guard let scan = scan(cursor) else { return SQLITE_ERROR }
        scan.advance()
        return SQLITE_OK
    }

    private static func isAtEnd(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?) -> Bool {
        scan(cursor)?.isAtEnd ?? true
    }

    private static func column(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?, context: OpaquePointer?, column: Int32) -> Int32 {
        guard let scan = scan(cursor) else { return SQLITE_ERROR }
        DataQueryAggregates.setResult(scan.cell(at: Int(column)), on: context)
        return SQLITE_OK
    }

    private static func rowid(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?, into rowid: UnsafeMutablePointer<sqlite3_int64>?) -> Int32 {
        guard let scan = scan(cursor), let rowid else { return SQLITE_ERROR }
        rowid.pointee = scan.rowid
        return SQLITE_OK
    }

    // MARK: - Memory

    private static func scan(_ cursor: UnsafeMutablePointer<sqlite3_vtab_cursor>?) -> DataQueryCursor? {
        guard let cursor else { return nil }
        let pointer = payload(of: UnsafeMutableRawPointer(cursor), header: MemoryLayout<sqlite3_vtab_cursor>.stride)
        return Unmanaged<DataQueryCursor>.fromOpaque(pointer).takeUnretainedValue()
    }

    /// `header` zeroed bytes for SQLite's struct, then `payload`.
    private static func allocate(header: Int, payload: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
        let alignment = MemoryLayout<UnsafeMutableRawPointer>.alignment
        let raw = UnsafeMutableRawPointer.allocate(byteCount: header + MemoryLayout<UnsafeMutableRawPointer>.stride, alignment: alignment)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: header)
        raw.storeBytes(of: payload, toByteOffset: header, as: UnsafeMutableRawPointer.self)
        return raw
    }

    private static func payload(of raw: UnsafeMutableRawPointer, header: Int) -> UnsafeMutableRawPointer {
        raw.load(fromByteOffset: header, as: UnsafeMutableRawPointer.self)
    }

    /// `xFilter`'s arguments as text; nil for one that is not text. Days and
    /// session ids are text, and SQLite orders any text above any number, so
    /// a limit like `day > 20250101` is no limit on the scan.
    private static func texts(_ count: Int32, _ arguments: UnsafeMutablePointer<OpaquePointer?>?) -> [String?] {
        guard let arguments else { return [] }
        return (0 ..< Int(count)).map { index in
            guard sqlite3_value_type(arguments[index]) == SQLITE_TEXT else { return nil }
            return sqlite3_value_text(arguments[index]).map { String(cString: $0) }
        }
    }
}
