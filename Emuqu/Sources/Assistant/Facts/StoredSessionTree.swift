import Foundation

/// A stored session as the archive persists it, as a `FactValue` tree, for
/// the cloud model. Only the stored fields `storedRecordAllowList` names
/// reach it, each under its stored key: the fields the named lookups send,
/// in their stored form. A field added to a session later stays out until it
/// is added there, so an identifier or a position never reaches a cloud model
/// by default.
///
/// The encoder differs from the archive's in one choice: dates are written
/// as ISO 8601 in the user's time zone, so a bedtime reads as the clock the
/// user saw rather than UTC.
enum StoredSessionTree {
    /// Which keys of a stored object pass.
    indirect enum StoredFields: Equatable, Sendable {
        /// The whole object as stored: a measurement whose every field the
        /// named lookups read. Format versions (`schemaVersion`) are left out
        /// at any depth.
        case whole
        /// Only these keys, each by its own rule.
        case only([String: StoredFields])

        /// The rule for `key` under this one; nil for a key it leaves out.
        func child(_ key: String) -> StoredFields? {
            switch self {
            case .whole: .whole
            case let .only(keys): keys[key]
            }
        }
    }

    /// The stored fields that reach the model, from the session's top level.
    /// Left out: the raw beats and per-second samples
    /// (`hrv.timeline.by_date` and `workout.timeline.by_date` read them), the
    /// GPS track and its fix times, HealthKit offsets, the strap's own
    /// identifier and everything else about how it recorded but its model
    /// and firmware, the assistant's own context, and format, sync and export
    /// bookkeeping.
    static let storedRecordAllowList: StoredFields = .only([
        "id": .whole, "startDate": .whole, "endDate": .whole, "state": .whole, "sessionType": .whole,
        "analysisResult": .whole, "recoveryScore": .whole, "tags": .whole, "notes": .whole, "importedMetrics": .whole,
        "deviceProvenance": .only(["deviceModel": .whole, "firmwareVersion": .whole]),
        "sleepStartMs": .whole, "sleepEndMs": .whole, "sleepSegments": .whole, "linkedSessionIds": .whole, "pausedDate": .whole,
        "dataSourceSummary": .whole, "sleepSnapshot": .whole, "sleepUserAdjusted": .whole, "windowUserAdjusted": .whole,
        "napRepaired": .whole, "vitalsSnapshot": .whole, "trainingSnapshot": .whole, "scoreBreakdown": .whole,
        "frozenReadiness": .whole, "autoWindowResult": .whole, "autoWindowScore": .whole, "hrvDataQuality": .whole,
        "perceivedReadiness": .whole, "morningFeeling": .whole, "morningFeelingTags": .whole,
        "workoutMetadata": workoutMetadataAllowList
    ])

    /// A workout's stored fields that reach the model: everything but the
    /// per-second samples, the HealthKit and pedometer offsets (row marks the
    /// samples they name are read with), the GPS track and its fix times and
    /// segments, the sensor trace and the effort tags. What measured
    /// the distance and where the route and elevation came from
    /// (`distanceSource`, `routeFromAppleHealth`, `elevationFromAppleHealth`,
    /// and the marks on the max heart rate, body weight and route names) are
    /// Emuqu's own record and reach it.
    private static let workoutMetadataAllowList: StoredFields = .only(Dictionary(uniqueKeysWithValues: [
        "sport", "distanceMeters", "distanceSource", "routeFromAppleHealth", "elevationFromAppleHealth", "maxHeartRateFromAppleHealth",
        "bodyWeightFromAppleHealth", "recognizedRouteFromAppleHealth", "extrapolationRouteFromAppleHealth", "elevationGainMeters", "elevationLossMeters", "splits", "laps", "liveMarkers", "pauseSpans",
        "activeSeconds", "hrrSamples", "decouplingPercent", "efficiencyFactor", "luciaTRIMP", "hrTSS", "metLoad", "activeKilocalories", "analysisSnapshot",
        "partialDataReason", "recoveredAt", "extrapolatedTRIMP", "extrapolationConfidence", "extrapolationRouteName",
        "recognizedRouteName", "weatherSnapshot", "workoutFeeling", "workoutFeelingNote", "averagePowerWatts",
        "normalizedPowerWatts", "peakPowerWatts", "powerTSS", "intensityFactor", "variabilityIndex", "ftpAtTimeOfSession",
        "strokeCount", "averageSplitSecPer500m", "dragFactor"
    ].map { ($0, StoredFields.whole) }))

    /// The session as stored, only its allowed fields.
    static func storedRecordTree(of session: HRVSession) -> FactValue {
        guard let data = attempt("assistant.storedRecord.encode", { try storedSessionJSONEncoder().encode(session) }),
              let object = attempt("assistant.storedRecord.parse", { try JSONSerialization.jsonObject(with: data) }),
              let tree = storedValue(object, fields: storedRecordAllowList)
        else { return .missing(reason: .internalError, detail: "the stored session could not be read") }
        return tree
    }

    /// Whether a stored path (dotted from the session's top level) reaches
    /// the model.
    static func isStoredPathAllowed(_ path: String) -> Bool {
        var rule = storedRecordAllowList
        for key in path.components(separatedBy: ".") {
            guard key != formatVersionKey, let next = rule.child(key) else { return false }
            rule = next
        }
        return true
    }

    /// A file format version: bookkeeping, left out at any depth.
    private static let formatVersionKey = "schemaVersion"

    /// The archive's own encoding (the session's `Codable` conformance), with
    /// dates in the user's time zone (the form every other date the
    /// assistant reads takes, `FactValue.localISO8601`) and a non-finite number written as text
    /// rather than failing the whole record.
    static func storedSessionJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, dateEncoder in
            var container = dateEncoder.singleValueContainer()
            try container.encode(FactValue.localISO8601(date))
        }
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return encoder
    }

    /// One JSON value as a fact value, only the keys `fields` lets through;
    /// nil for a JSON null, which is left out.
    private static func storedValue(_ object: Any, fields: StoredFields) -> FactValue? {
        if let dictionary = object as? [String: Any] { return .record(storedFields(dictionary, fields: fields)) }
        if let array = object as? [Any] { return .list(array.compactMap { storedValue($0, fields: fields) }) }
        if let text = object as? String { return .string(text) }
        if let number = object as? NSNumber { return storedNumber(number) }
        return nil
    }

    /// An object's fields, each under its stored key, the ones `fields`
    /// names or all of them for a whole object, format versions out.
    private static func storedFields(_ dictionary: [String: Any], fields: StoredFields) -> [String: FactValue] {
        var kept: [String: FactValue] = [:]
        for (key, child) in dictionary where key != formatVersionKey {
            if let rule = fields.child(key) { kept[key] = storedValue(child, fields: rule) }
        }
        return kept
    }

    /// JSON numbers keep their kind: a boolean, a whole number, or a decimal.
    private static func storedNumber(_ number: NSNumber) -> FactValue {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return .boolean(number.boolValue) }
        if CFNumberIsFloatType(number) { return .double(number.doubleValue) }
        return .integer(number.intValue)
    }
}
