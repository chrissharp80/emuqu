import Foundation

/// One value in a `data_query` table or result: the four kinds SQLite stores.
enum DataQueryCell: Equatable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)

    /// The cell a record field becomes. A date is local wall-clock text
    /// (`DataQueryCell.localTime`), so SQLite's date functions and string
    /// comparison both work on it; a true/false is 1/0; a list or record is
    /// JSON text, which SQLite's `json_each` can read; an absent value is NULL.
    static func cell(from value: FactValue) -> DataQueryCell {
        switch value {
        case let .integer(number): .integer(Int64(number))
        case let .double(number): number.isFinite ? .real(number) : .null
        case let .string(text): .text(text)
        case let .date(date): .text(localTime(date))
        case let .durationSec(seconds): .integer(Int64(seconds))
        case let .boolean(flag): .integer(flag ? 1 : 0)
        case .missing: .null
        case .list, .record: jsonText(value).map(DataQueryCell.text) ?? .null
        }
    }

    /// The value a result cell is handed back to the model as.
    var factValue: FactValue {
        switch self {
        case .null: .missing(reason: .notRecorded)
        case let .integer(number): .integer(Int(clamping: number))
        case let .real(number): .double(number)
        case let .text(text): .string(text)
        }
    }

    /// `date` as local wall-clock text, "yyyy-MM-dd HH:mm:ss.SSS". A caller
    /// writing many rows passes one `localTimeFormatter()` for all of them.
    static func localTime(_ date: Date, formatter: DateFormatter = localTimeFormatter()) -> String {
        formatter.string(from: date)
    }

    static func localTimeFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }

    /// A list or record as compact JSON, or nil when it does not encode.
    private static func jsonText(_ value: FactValue) -> String? {
        guard JSONSerialization.isValidJSONObject(jsonObject(value)) else { return nil }
        do {
            let data = try JSONSerialization.data(withJSONObject: jsonObject(value), options: [.sortedKeys])
            return String(data: data, encoding: .utf8)
        } catch {
            // isValidJSONObject passed, so this does not fail; if it ever
            // does, the cell is NULL rather than a wrong value.
            return nil
        }
    }

    private static func jsonObject(_ value: FactValue) -> Any {
        switch value {
        case let .list(items): items.map(jsonObject)
        case let .record(fields): fields.mapValues(jsonObject)
        default: jsonScalar(cell(from: value))
        }
    }

    private static func jsonScalar(_ cell: DataQueryCell) -> Any {
        switch cell {
        case .null: NSNull()
        case let .integer(number): number
        case let .real(number): number
        case let .text(text): text
        }
    }
}
