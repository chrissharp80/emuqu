import Foundation

/// Every pace, distance, elevation, speed and temperature a read tool
/// returns, also said in the user's own units, and every date with its
/// weekday and how many days ago it was.
///
/// Facts keep metric numbers: seconds per kilometre, metres, degrees
/// Celsius. A model asked to say them in miles or Fahrenheit has to convert,
/// and models convert wrongly (340 s/km read as "5:40 per mile"; it is 9:07).
/// Each such field gets a sibling display string ("9:07 /mi", "3.11 mi",
/// "+0.7 °F"), so the model quotes instead of converting. A date arrives as
/// ISO text, from which a model can name the wrong weekday, so each date
/// gets `<key>_weekday` and `<key>_days_ago` beside it.
enum UnitDisplay {
    /// The user's unit choices, read once per annotation.
    struct Units: Sendable {
        let length: UnitsPreference
        let temperature: TemperatureUnit

        /// The length units from the device and the temperature unit from
        /// the registry's settings (`user.settings.temperature_unit`).
        @MainActor
        static func current(from registry: FactResolverRegistry) async -> Units {
            let named = await registry.resolveAsync("user.settings.temperature_unit")
            let fahrenheit = if case .string("fahrenheit") = named { true } else { false }
            return Units(length: UnitsPreferenceStore.current, temperature: fahrenheit ? .fahrenheit : .celsius)
        }
    }

    /// `value` with display strings added. A bare number from a measured
    /// field (`field` names it) becomes a record holding the number and its
    /// display. Days ago count back from `now`.
    static func annotate(_ value: FactValue, field: String? = nil, units: Units, now: Date) -> FactValue {
        switch value {
        case let .record(fields):
            return .record(unitAnnotated(fields, units: units, now: now))
        case let .list(items):
            return .list(items.map { annotate($0, units: units, now: now) })
        case let .double(number):
            guard let field, let display = unitDisplayText(field, number, units: units) else { return value }
            return .record([field: value, unitDisplayKey(for: field): .string(display)])
        default:
            return value
        }
    }

    private static func unitAnnotated(_ fields: [String: FactValue], units: Units, now: Date) -> [String: FactValue] {
        var out = fields.mapValues { annotate($0, units: units, now: now) }
        for (key, value) in fields {
            out[unitDisplayKey(for: key)] = out[unitDisplayKey(for: key)] ?? unitDisplayValue(key, value, units: units)
            out.merge(unitDateFields(key, value, now: now)) { current, _ in current }
        }
        return out
    }

    /// The weekday (in the user's time zone) and calendar days before `now`'s day.
    private static func unitDateFields(_ key: String, _ value: FactValue, now: Date) -> [String: FactValue] {
        guard case let .date(date) = value else { return [:] }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "EEEE"
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        return ["\(key)_weekday": .string(formatter.string(from: date)), "\(key)_days_ago": .integer(days)]
    }

    /// The display of a measured number, or of a list of them ("4:58 /mi"
    /// for each split pace); nil when the field is not a measure.
    private static func unitDisplayValue(_ key: String, _ value: FactValue, units: Units) -> FactValue? {
        if let number = unitDisplayNumber(value) { return unitDisplayText(key, number, units: units).map(FactValue.string) }
        guard case let .list(items) = value, !items.isEmpty else { return nil }
        let displays = items.compactMap { unitDisplayNumber($0).flatMap { unitDisplayText(key, $0, units: units) } }
        return displays.count == items.count ? .list(displays.map(FactValue.string)) : nil
    }

    private static func unitDisplayNumber(_ value: FactValue) -> Double? {
        switch value {
        case let .double(number): number.isFinite ? number : nil
        case let .integer(number): Double(number)
        default: nil
        }
    }

    // MARK: - Which fields

    enum UnitMeasure {
        case unitPace, unitDistance, unitElevation, unitTemperature, unitTemperatureDeviation, unitSpeed
    }

    /// Suffixes naming metres, and the one naming a speed in metres per second.
    private static let unitMetreSuffixes = ["_meters", "_m"]

    /// The measure a field holds, by its name's suffix.
    static func unitMeasure(of key: String) -> UnitMeasure? {
        if key.contains("sec_per_km"), !key.contains("delta"), !key.contains("_vs_") { return .unitPace }
        if key.hasSuffix("_c") || key.contains("_c_") { return key.contains("deviation") ? .unitTemperatureDeviation : .unitTemperature }
        if key.hasSuffix("_m_per_s") || key.hasSuffix("_kmh") { return .unitSpeed }
        guard unitMetreSuffixes.contains(where: key.hasSuffix) else { return nil }
        if key.contains("distance") || key.hasPrefix("length") { return .unitDistance }
        if ["altitude", "elevation", "ascent", "descent", "gain"].contains(where: key.contains) { return .unitElevation }
        return nil
    }

    /// `current_pace_sec_per_km` → `current_pace_display`,
    /// `threshold_sec_per_km` → `threshold_pace_display`,
    /// `distance_m` → `distance_display`, `weather_temperature_c` →
    /// `weather_temperature_display`.
    static func unitDisplayKey(for key: String) -> String {
        if key.contains("paces_sec_per_km") { return key.replacingOccurrences(of: "paces_sec_per_km", with: "pace_displays") }
        if key.contains("pace_sec_per_km") { return key.replacingOccurrences(of: "pace_sec_per_km", with: "pace_display") }
        if key.contains("sec_per_km") { return key.replacingOccurrences(of: "sec_per_km", with: "pace_display") }
        for suffix in ["_m_per_s", "_kmh", "_meters", "_m", "_c"] where key.hasSuffix(suffix) {
            return String(key.dropLast(suffix.count)) + "_display"
        }
        return key + "_display"
    }

    // MARK: - Formatting

    static func unitDisplayText(_ key: String, _ number: Double, units: Units) -> String? {
        guard let measure = unitMeasure(of: key) else { return nil }
        return unitDisplayFormatted(measure, key.hasSuffix("_kmh") ? number / 3.6 : number, units: units)
    }

    static func unitDisplayFormatted(_ measure: UnitMeasure, _ number: Double, units: Units) -> String? {
        switch measure {
        case .unitPace: units.length.formatPace(secondsPerMeter: number / 1_000)
        case .unitDistance: units.length.formatDistance(meters: number)
        case .unitElevation: units.length.formatElevation(meters: number)
        case .unitTemperature: unitTemperatureText(units.temperature == .fahrenheit ? number * 9 / 5 + 32 : number, units.temperature, signed: false)
        case .unitTemperatureDeviation: unitTemperatureText(units.temperature.convert(number), units.temperature, signed: true)
        case .unitSpeed: unitSpeedText(number, length: units.length)
        }
    }

    /// A speed in metres per second as mph or km/h.
    static func unitSpeedText(_ metersPerSecond: Double, length: UnitsPreference) -> String {
        length.resolved == .imperial
            ? String(format: "%.1f mph", metersPerSecond * 3_600 / UnitConstants.metersPerMile)
            : String(format: "%.1f km/h", metersPerSecond * 3.6)
    }

    private static func unitTemperatureText(_ value: Double, _ unit: TemperatureUnit, signed: Bool) -> String {
        String(format: signed ? "%+.1f %@" : "%.1f %@", value, unit.symbol)
    }
}
