// The weather stored with a workout, for the heat-acclimatization model.

import Foundation

/// Persisted weather at a workout, for the heat-acclimatization model.
/// A slim Codable mirror of the live `WorkoutAIContext.WeatherSnapshot`
/// (which is transient/Equatable-only). All temperatures in °C.
struct WorkoutWeatherSnapshot: Codable, Equatable, Sendable {
    let temperatureC: Double
    let apparentTemperatureC: Double?
    let relativeHumidityPercent: Double
    let windKMH: Double?
    let conditions: String?
    /// When the weather was observed: the fetch time for a live capture, the
    /// workout start for weather read from Apple Health.
    let observedAt: Date
    /// True on a stored snapshot filled in later from a weather archive;
    /// decoded so those records load. A snapshot taken now is `false`.
    let backfilled: Bool
}
