// The weather Apple Watch saves with an outdoor workout, read from its
// HealthKit metadata.

import Foundation
import HealthKit

extension WorkoutWeatherSnapshot {
    /// The weather Apple Watch saves with an outdoor workout (HealthKit's
    /// temperature and humidity metadata). Nil unless both are present.
    init?(healthKitMetadata metadata: [String: Any]?, observedAt: Date) {
        guard let temperature = metadata?[HKMetadataKeyWeatherTemperature] as? HKQuantity,
              let humidity = metadata?[HKMetadataKeyWeatherHumidity] as? HKQuantity,
              temperature.is(compatibleWith: .degreeCelsius()),
              humidity.is(compatibleWith: .percent()) else { return nil }
        self.init(
            temperatureC: temperature.doubleValue(for: .degreeCelsius()),
            apparentTemperatureC: nil,
            relativeHumidityPercent: humidity.doubleValue(for: .percent()) * 100,
            windKMH: nil,
            conditions: nil,
            observedAt: observedAt,
            backfilled: false
        )
    }
}
