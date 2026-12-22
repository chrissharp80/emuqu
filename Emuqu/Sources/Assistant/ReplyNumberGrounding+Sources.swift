import Foundation

/// What a number is a reading of, as far as its unit tells: 53 ms is never a
/// heart rate of 53. A number with no unit has no kind.
enum GroundingKind: Sendable, Equatable {
    case milliseconds, beatsPerMinute, percent, duration, distance, pace, power, temperature, score, count

    /// Whether a stated number of kind `stated` may come from a source value
    /// of kind `source`: only when they are the same, or either says nothing.
    static func mayGround(stated: GroundingKind?, from source: GroundingKind?) -> Bool {
        stated == nil || source == nil || stated == source
    }

    /// The kind a stored field holds, read from the unit its name ends in
    /// (`rmssd_ms`, `overnight_nadir_hr_bpm`, `avg_pace_sec_per_km`, the
    /// suffixes `AnalyzeDataSource.analyzeDataUnit` reads) or from a name
    /// that is its own unit (`score`). Nil when the name says nothing, or
    /// names a rate (`_per_min`, `_kmh`).
    static func ofField(_ name: String) -> GroundingKind? {
        let name = name.lowercased()
        if let named = namedFields[name] { return named }
        return fieldSuffixes.first { name.hasSuffix($0.suffix) }?.kind
    }

    /// The kind a unit word written after a number names
    /// (`ReplyNumberGrounding.unitWord`, already in English), nil for none.
    /// "m" and "/min" stay nil: minutes or metres, a heart rate or a cadence.
    static func ofStatedUnit(_ unit: String) -> GroundingKind? {
        if unit.hasPrefix("°") { return .temperature }
        return statedUnits.first { $0.units.contains(unit) }?.kind
    }

    /// Suffixes in the order they are tried, so a pace's `_sec_per_km` is
    /// read before its `_km`, and a rate before the unit it is a rate of.
    private static let fieldSuffixes: [(suffix: String, kind: GroundingKind?)] = [
        ("_sec_per_km", .pace), ("_sec_per_mi", .pace), ("_sec_per_500m", .pace), ("_per_min", nil), ("_per_hr", nil),
        ("_kmh", nil), ("_ms2", nil), ("_ms", .milliseconds), ("_bpm", .beatsPerMinute), ("_hr", .beatsPerMinute),
        ("_percent", .percent), ("_pct", .percent), ("_minutes", .duration), ("_min", .duration), ("_seconds", .duration),
        ("_sec", .duration), ("_hours", .duration), ("_meters", .distance), ("_m", .distance), ("_km", .distance),
        ("_watts", .power), ("_w", .power), ("_c", .temperature), ("_f", .temperature), ("_score", .score), ("_count", .count)
    ]

    /// Field names that are their unit.
    private static let namedFields: [String: GroundingKind] = [
        "hr": .beatsPerMinute, "score": .score, "previous_score": .score, "percent_change": .percent, "n": .count, "count": .count
    ]

    /// Unit words, as `unitWord` writes them, by the kind they name.
    private static let statedUnits: [(kind: GroundingKind, units: Set<String>)] = [
        (.milliseconds, ["ms"]),
        (.beatsPerMinute, ["bpm", "beats"]),
        (.percent, ["%", "percent"]),
        (.pace, ["/mi", "/km"]),
        (.power, ["w", "watt", "watts"]),
        (.duration, ["h", "hr", "hrs", "hour", "hours", "min", "mins", "minute", "minutes", "sec", "secs", "second", "seconds", "s"]),
        (.distance, ["km", "kilometer", "kilometers", "kilometre", "kilometres", "mi", "mile", "miles", "ft", "feet", "foot", "meter", "meters", "metre", "metres"]),
        (.temperature, ["degree", "degrees"])
    ]
}

/// One value the model was given this turn, with the kind its unit gives.
struct GroundingValue: Sendable, Equatable {
    let value: Double
    /// Nil when nothing says what it measures.
    let kind: GroundingKind?
}

/// Everything a reply's numbers may come from this turn, by where it came
/// from. Flo's own earlier replies are not a source: a number it made up
/// once is not data the next time.
struct GroundingSources: Sendable {
    /// Tool results as the model read them (`FactValue.toToolResultJSON`),
    /// Apple's in-session ones included.
    var toolResults: [String] = []
    /// The data the app wrote for the model: the cloud live-state block and
    /// the prompt's data section (`AssistantSystemPrompt.currentDataSection`).
    var appData: [String] = []
    /// The user's own messages: a value the user states is theirs to use.
    var userStated: [String] = []

    /// No source: every stated number is ungrounded.
    static let none = GroundingSources()

    /// Every value of every source, each with its kind.
    var values: [GroundingValue] {
        toolResults.flatMap(ReplyNumberGrounding.groundingValues(inSource:))
            + (appData + userStated).flatMap(ReplyNumberGrounding.groundingValues(inText:))
    }
}

extension ReplyNumberGrounding {
    /// A tool result's values, each with the kind its field name gives, and
    /// how many items each list holds, so "26 nights" grounds on a list of
    /// 26 nights. Sums and means of a list are not added: the app computes
    /// those. A result that is not JSON is read as text.
    static func groundingValues(inSource source: String) -> [GroundingValue] {
        guard let first = source.first(where: { !$0.isWhitespace }), first == "{" || first == "[" else { return groundingValues(inText: source) }
        do {
            let object = try JSONSerialization.jsonObject(with: Data(source.utf8))
            return groundingValues(in: object, field: "", metric: nil)
        } catch {
            debugLog("[Grounding] a tool result that opens like JSON did not parse; read as text (\(source.count) chars)", level: .info)
            return groundingValues(inText: source)
        }
    }

    /// The numbers in free text, each with the kind of the unit written
    /// after it, and each pace as written ("9:07 /mi"). On a line that
    /// states a change ("difference -7.0 ms"), a drop is also its size, as a
    /// reply says it ("7 ms lower").
    static func groundingValues(inText text: String) -> [GroundingValue] {
        let numbers = plainNumbers(in: text).map { GroundingValue(value: $0.value, kind: GroundingKind.ofStatedUnit(unitWord(after: $0.after.lowercased()))) }
        let paces = statedNumbers(inPacesOf: text).map { GroundingValue(value: $0, kind: .pace) }
        return numbers + paces + changeSizes(inText: text)
    }

    /// Words that mark a line of the app's own change figures.
    private static let changeLineMarkers = ["difference", "percent_change"]

    /// The size of each drop on a line that states a change.
    private static func changeSizes(inText text: String) -> [GroundingValue] {
        text.split(separator: "\n").filter { line in changeLineMarkers.contains { line.contains($0) } }.flatMap { line in
            plainNumbers(in: String(line)).filter { $0.value < 0 }.map { GroundingValue(value: -$0.value, kind: GroundingKind.ofStatedUnit(unitWord(after: $0.after.lowercased()))) }
        }
    }

    /// Statistic fields that take the kind of the record's `metric`
    /// (`analyze_data` returns `"metric":"rmssd_ms"` beside `"mean":45.2`).
    private static let statisticFields: Set<String> = [
        "value", "value_a", "value_b", "mean", "median", "min", "max", "sum", "stdev", "first_value", "last_value",
        "change", "difference", "slope_per_day", "slope_per_week", "normal_range_low", "normal_range_high"
    ]

    /// Change fields whose size is said without its sign ("46 minutes earlier").
    private static let changeFields: Set<String> = ["change", "difference", "percent_change", "slope_per_day", "slope_per_week"]

    private static func groundingValues(in object: Any, field: String, metric: GroundingKind?) -> [GroundingValue] {
        switch object {
        case let list as [Any]:
            return [GroundingValue(value: Double(list.count), kind: .count)] + list.flatMap { groundingValues(in: $0, field: field, metric: metric) }
        case let record as [String: Any]:
            let recordMetric = (record["metric"] as? String).flatMap(GroundingKind.ofField) ?? metric
            return record.flatMap { key, value in groundingValues(in: value, field: key, metric: recordMetric) }
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            return numberValues(number.doubleValue, field: field, metric: metric)
        case let text as String:
            return groundingValues(inText: text)
        default:
            return []
        }
    }

    /// A field's number with its kind, and its size when it is a drop.
    private static func numberValues(_ value: Double, field: String, metric: GroundingKind?) -> [GroundingValue] {
        let kind = GroundingKind.ofField(field) ?? (statisticFields.contains(field) ? metric : nil)
        let size = changeFields.contains(field) && value < 0 ? [GroundingValue(value: -value, kind: kind)] : []
        return [GroundingValue(value: value, kind: kind)] + size
    }
}
