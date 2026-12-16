import CoreLocation
import Foundation
@preconcurrency import HealthKit
import os

/// Reads what the VO2max estimate needs from Apple Health: workouts recorded
/// by Apple Watch or other apps (the Imported profile of section 4.1), body
/// weight history and resting heart rate history.
@MainActor
struct VO2HealthReader {
    let access: HealthKitAccess
    let training: TrainingHealthQueries

    static let queryTimeout: TimeInterval = 30
    static let worstVerticalAccuracy = 10.0
    static let firstWatchWithBarometer = 3

    /// Walks, hikes and runs that other sources recorded; nil when Apple
    /// Health did not answer (a timeout or a locked store), which is not the
    /// same as having none.
    func importedWorkouts(from start: Date, to end: Date) async -> [HKWorkout]? {
        guard access.isAvailable else { return [] }
        let predicate = TrainingHealthQueries.otherSourcesWorkoutPredicate(from: start, to: end)
        let samples: [HKSample]? = await access.runBoundedQuery(timeout: Self.queryTimeout) { finish in
            HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, results, error in
                finish(Self.answered(results ?? [], error: error))
            }
        }
        return samples.map { $0.compactMap { $0 as? HKWorkout }.filter { Self.activity($0) != nil } }
    }

    /// The results, none when the app may not read them, or nil for any other
    /// error (as `TrainingHealthQueries.workoutSummaries` tells them apart).
    nonisolated static func answered<T>(_ results: T, error: (any Error)?) -> T? {
        guard let error else { return results }
        return TrainingHealthQueries.isUnauthorizedAnswer(error) ? results : nil
    }

    static func activity(_ workout: HKWorkout) -> VO2Activity? {
        switch workout.workoutActivityType {
        case .walking: .walk
        case .hiking: .hike
        case .running: .run
        default: nil
        }
    }

    /// The app's sport for an imported workout, for the detail view's list.
    static func sport(_ workout: HKWorkout) -> Sport? {
        switch activity(workout) {
        case .walk: .walk
        case .hike: .hike
        case .run: .run
        case .trailRun: .trailRun
        case .ride: .bike
        case nil: nil
        }
    }

    /// Every body-mass reading, kg; nil when Apple Health did not answer.
    func bodyMassHistory() async -> [VO2DatedValue]? {
        await quantityHistory(.bodyMass, unit: .gramUnit(with: .kilo))
    }

    /// Every Apple Health resting heart rate, bpm; nil when it did not answer.
    func restingHeartRateHistory() async -> [VO2DatedValue]? {
        await quantityHistory(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()))
    }

    private func quantityHistory(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit) async -> [VO2DatedValue]? {
        guard access.isAvailable, let type = HKTypes.quantity(identifier) else { return [] }
        let values: [VO2DatedValue]? = await access.runBoundedQuery(timeout: Self.queryTimeout) { finish in
            HKSampleQuery(sampleType: type, predicate: nil, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, results, error in
                finish(Self.answered(Self.datedValues(results, unit: unit), error: error))
            }
        }
        return values?.sorted { $0.date < $1.date }
    }

    nonisolated static func datedValues(_ samples: [HKSample]?, unit: HKUnit) -> [VO2DatedValue] {
        (samples ?? []).compactMap { $0 as? HKQuantitySample }.map { VO2DatedValue(date: $0.startDate, value: $0.quantity.doubleValue(for: unit)) }
    }

    /// One imported workout as the engine's input. Altitude is accepted only
    /// from an Apple Watch with a barometer and fixes of 10 m vertical
    /// accuracy or better; anything else is recorded but not used.
    func input(for workout: HKWorkout) async -> Result<VO2WorkoutInput, VO2NotUsedReason> {
        guard let activity = Self.activity(workout) else { return .failure(.indoor) }
        guard Self.hasBarometer(workout.device) else { return .failure(.noAltitude) }
        let route = await training.segmentedRoute(for: workout).fixes
        let altitudes = route.filter { $0.verticalAccuracy >= 0 && $0.verticalAccuracy <= Self.worstVerticalAccuracy }
        guard !altitudes.isEmpty else { return .failure(.noAltitude) }
        let start = workout.startDate
        let duration = workout.endDate.timeIntervalSince(start)
        let heartRates = await heartRates(during: workout).filter { $0.start >= 0 && $0.end <= duration }
        return .success(VO2WorkoutInput(
            id: workout.uuid.uuidString, start: start, clockDuration: duration,
            activity: activity, profile: .imported, fixes: route.map { Self.fix($0, start: start) },
            altitudes: altitudes.map { VO2AltitudeSample(time: $0.timestamp.timeIntervalSince(start), meters: $0.altitude) },
            medianAltitude: VO2Statistics.median(altitudes.map(\.altitude)), heartRates: heartRates,
            cadence: [], power: [], pauses: Self.pauses(workout), temperatureCelsius: Self.temperature(workout),
            surfaceTag: nil, packKg: 0, usedPoles: false, isIndoor: Self.isIndoor(workout), lowOvernightHRV: false
        ))
    }

    /// Section 18.3: an Apple Watch workout's route, on the clock of an
    /// older app workout that starts at `start`, for that workout to use.
    /// Nil unless the Watch has a barometer and the route has altitude of
    /// 10 m vertical accuracy or better, as for the Watch workout itself.
    func borrowedTrack(from workout: HKWorkout, start: Date) async -> VO2ArchiveTrack.Track? {
        guard Self.hasBarometer(workout.device) else { return nil }
        let route = await training.segmentedRoute(for: workout).fixes
        let altitudes = route.filter { $0.verticalAccuracy >= 0 && $0.verticalAccuracy <= Self.worstVerticalAccuracy }
        guard !altitudes.isEmpty else { return nil }
        return VO2ArchiveTrack.Track(
            fixes: route.map { Self.fix($0, start: start) },
            altitudes: altitudes.map { VO2AltitudeSample(time: $0.timestamp.timeIntervalSince(start), meters: $0.altitude) },
            profile: .imported
        )
    }

    static func fix(_ location: CLLocation, start: Date) -> VO2Fix {
        VO2Fix(
            time: location.timestamp.timeIntervalSince(start), latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude, horizontalAccuracy: location.horizontalAccuracy,
            chipSpeed: location.speed, speedAccuracy: location.speedAccuracy
        )
    }

    /// Apple Watch Series 3 and later carry a barometric altimeter.
    static func hasBarometer(_ device: HKDevice?) -> Bool {
        guard let device, device.model == "Watch", let hardware = device.hardwareVersion else { return false }
        let digits = hardware.drop { !$0.isNumber }.prefix { $0.isNumber }
        return (Int(digits) ?? 0) >= firstWatchWithBarometer
    }

    static func pauses(_ workout: HKWorkout) -> [VO2Pause] {
        TrainingHealthQueries.pauseWindows(of: workout).map {
            VO2Pause(start: $0.lowerBound.timeIntervalSince(workout.startDate), end: $0.upperBound.timeIntervalSince(workout.startDate))
        }
    }

    static func temperature(_ workout: HKWorkout) -> Double? {
        (workout.metadata?[HKMetadataKeyWeatherTemperature] as? HKQuantity)?.doubleValue(for: .degreeCelsius())
    }

    static func isIndoor(_ workout: HKWorkout) -> Bool {
        (workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool) ?? false
    }
}
