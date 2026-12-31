import Foundation

// MARK: - JSON Parsing

extension RRDataImporter {
    // MARK: - JSON Parsing

    /// The most JSON values a beat can take: a sample object with a few
    /// fields ({"rr": 812, "t": 0, "hr": 74}) is one object and three
    /// values, and 8 leaves room for more.
    static let maxJSONValuesPerBeat = 8

    /// Throws `.tooLarge` when `content` holds more JSON values than
    /// `maxValues`, before the decoder builds an object for every one. Every
    /// value but the outermost follows a `[`, `{` or `,`, so their count
    /// bounds the values (commas inside strings only raise it).
    static func requireJSONValueCount(
        _ content: String, maxValues: Int = maxBeatsPerRecording * maxJSONValuesPerBeat
    ) throws {
        let openers = content.utf8.count { $0 == UInt8(ascii: ",") || $0 == UInt8(ascii: "[") || $0 == UInt8(ascii: "{") }
        guard openers < maxValues else { throw ImportError.tooLarge }
    }

    func parseJSON(_ content: String) throws -> ([Int], [String: String], Date?) {
        try Self.requireJSONValueCount(content)
        guard let data = content.data(using: .utf8) else {
            throw ImportError.unreadableFile
        }
        // Try parsing as array of numbers first
        if let array = try? JSONDecoder().decode([Double].self, from: data) {
            return (storableRRs(array, in: "JSON array") { Self.storableRR(convertToMilliseconds($0)) }, [:], nil)
        }
        // Try parsing as structured HRV export
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return try parseStructuredJSON(dict)
        }
        // Try parsing as array of dicts with RR field
        if let arrayOfDicts = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let rrValues = storableRRs(arrayOfDicts, in: "JSON samples") { rrMilliseconds(in: $0) }
            if !rrValues.isEmpty {
                return (rrValues, [:], nil)
            }
        }
        throw ImportError.invalidFormat(String(localized: "Unable to parse JSON as RR data", bundle: LanguageManager.appBundle))
    }

    /// The RR interval one sample dictionary carries, under whichever of the
    /// field spellings exporters use. Nil when the sample names none of them,
    /// or its value is outside `storableRRRange`.
    private func rrMilliseconds(in item: [String: Any]) -> Int? {
        if let rr = item["rr"] as? Double { return Self.storableRR(convertToMilliseconds(rr)) }
        if let rr = item["RR"] as? Double { return Self.storableRR(convertToMilliseconds(rr)) }
        if let rr = item["rr_ms"] as? Double { return Self.storableRR(roundedMilliseconds: rr) }
        if let rr = item["rrInterval"] as? Double { return Self.storableRR(convertToMilliseconds(rr)) }
        return nil
    }

    /// An interval already in milliseconds ("rr_ms": 812.5), rounded to the
    /// whole millisecond, or nil outside `storableRRRange`. The range is
    /// checked on the Double, so `Int(_:)` never sees a non-finite or huge
    /// value.
    static func storableRR(roundedMilliseconds value: Double) -> Int? {
        let ms = value.rounded()
        let range = Double(storableRRRange.lowerBound) ... Double(storableRRRange.upperBound)
        guard ms.isFinite, range.contains(ms) else { return nil }
        return Int(ms)
    }

    func parseStructuredJSON(_ dict: [String: Any]) throws -> ([Int], [String: String], Date?) {
        let rrValues = structuredRRValues(dict)
        guard !rrValues.isEmpty else {
            throw ImportError.noRRData
        }
        var metadata: [String: String] = [:]
        if let device = dict["device"] as? String {
            metadata["device"] = device
        }
        if let notes = dict["notes"] as? String {
            metadata["notes"] = notes
        }
        var recordingDate: Date?
        if let date = dict["date"] as? String ?? dict["timestamp"] as? String ?? dict["recordingDate"] as? String {
            // The file holds one date, so that date decides its order.
            recordingDate = parseDate(date, slashOrder: Self.slashDateOrder(of: [date]))
        }
        return (rrValues, metadata, recordingDate)
    }

    /// RR intervals under whichever of the common top-level keys the export
    /// used. First key that holds a numeric array wins.
    private func structuredRRValues(_ dict: [String: Any]) -> [Int] {
        let rrKeys = ["rr", "RR", "rr_intervals", "rrIntervals", "RRIntervals", "ibi", "IBI", "nn", "NN"]
        for key in rrKeys {
            if let values = numericArray(dict[key]) { return values }
        }
        return []
    }

    /// A numeric array, converted like every other format: values under 10 are
    /// seconds, the rest milliseconds. `JSONSerialization` hands numbers over
    /// as `NSNumber`, which bridges to `Double` whether the file wrote 800 or
    /// 0.8, so one `[Double]` read covers both. Values outside
    /// `storableRRRange` are dropped.
    private func numericArray(_ value: Any?) -> [Int]? {
        (value as? [Double]).map { values in
            storableRRs(values, in: "JSON") { Self.storableRR(convertToMilliseconds($0)) }
        }
    }

    /// The RR intervals `rr` reads from `values`, with the values it reads
    /// none from counted (`ImportErrorLog.skipped`).
    private func storableRRs<Value>(_ values: [Value], in format: String, _ rr: (Value) -> Int?) -> [Int] {
        let kept = values.compactMap(rr)
        ImportErrorLog.skipped(values.count - kept.count, of: values.count, in: format, "values with no RR in the storable range")
        return kept
    }
}
