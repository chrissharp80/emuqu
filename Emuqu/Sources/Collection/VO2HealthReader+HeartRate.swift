import Foundation
@preconcurrency import HealthKit
import os

extension VO2HealthReader {
    /// Heart rate during an imported workout through the quantity-series
    /// query, because older workouts are stored in condensed form. Each value
    /// keeps its own start and end; nothing is interpolated across a gap.
    /// Nil when the read failed or timed out, which is not the same as none.
    func heartRates(during workout: HKWorkout) async -> [VO2HeartRateReading]? {
        guard access.isAvailable, let type = HKTypes.quantity(.heartRate) else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate, options: [])
        let collected = OSAllocatedUnfairLock(initialState: [VO2HeartRateReading]())
        let start = workout.startDate
        let readings: [VO2HeartRateReading]? = await access.runBoundedQuery(timeout: Self.queryTimeout) { finish in
            Self.seriesQuery(type, predicate: predicate, start: start, collected: collected, finish: finish)
        }
        return readings?.sorted { $0.start < $1.start }
    }

    nonisolated static func seriesQuery(
        _ type: HKQuantityType, predicate: NSPredicate, start: Date,
        collected: OSAllocatedUnfairLock<[VO2HeartRateReading]>, finish: @escaping @Sendable ([VO2HeartRateReading]?) -> Void
    ) -> HKQuery {
        HKQuantitySeriesSampleQuery(quantityType: type, predicate: predicate) { _, quantity, interval, _, done, error in
            if let quantity, let interval { append(reading(quantity, interval: interval, start: start), to: collected) }
            if done || error != nil { finish(answered(contents(of: collected), error: error)) }
        }
    }

    nonisolated static func append(_ reading: VO2HeartRateReading, to collected: OSAllocatedUnfairLock<[VO2HeartRateReading]>) {
        collected.withLock { $0.append(reading) }
    }

    nonisolated static func contents(of collected: OSAllocatedUnfairLock<[VO2HeartRateReading]>) -> [VO2HeartRateReading] {
        collected.withLock { $0 }
    }

    nonisolated static func reading(_ quantity: HKQuantity, interval: DateInterval, start: Date) -> VO2HeartRateReading {
        VO2HeartRateReading(
            start: interval.start.timeIntervalSince(start), end: interval.end.timeIntervalSince(start),
            bpm: quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())), isWrist: true, correctedBeatShare: nil
        )
    }
}
