import Foundation
import HealthKit

extension TrainingHealthQueries {
    /// One outdoor workout reduced to what the heat-acclimatization model
    /// needs: when it happened, how long it lasted, and the weather saved
    /// with it. The weather is the temperature and humidity Apple Watch
    /// writes into the workout's metadata; workouts from other sources
    /// usually carry none and add no heat exposure.
    struct HeatWorkoutInput: Sendable, Equatable {
        let date: Date
        let durationMinutes: Double
        let weather: WorkoutWeatherSnapshot?
    }

    /// Fetch outdoor workouts over the last `days` for heat-stimulus scoring.
    /// This reads the SAME HealthKit workout store the training-load model
    /// uses — so it covers the user's full history (years of Apple Watch /
    /// Garmin / Strava sessions), not just workouts recorded inside the app.
    ///
    /// Excludes indoor sessions: a treadmill run or gym session in a
    /// climate-controlled room carries no heat stimulus even on a hot day, so
    /// counting it would over-state acclimation. A workout is treated as
    /// indoor when its `HKMetadataKeyIndoorWorkout` flag is true, or when its
    /// activity type isn't one that's normally done outdoors.
    ///
    /// Emuqu's own exports are left out, as for the load
    /// (`otherSourcesWorkoutPredicate`): the archive holds those sessions,
    /// and an export stays in Health after its session is trashed.
    ///
    /// Nil when the query failed or timed out, which is not the same as no
    /// outdoor workouts.
    func fetchOutdoorWorkoutsForHeat(days: Int) async -> [HeatWorkoutInput]? {
        guard access.isAvailable else { return [] }
        let calendar = Calendar.current
        let end = Date()
        let startOfToday = calendar.startOfDay(for: end)
        guard let start = calendar.date(byAdding: .day, value: -days, to: startOfToday) else { return [] }
        let predicate = Self.otherSourcesWorkoutPredicate(from: start, to: end)
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return await access.runBoundedQuery(timeout: HealthKitAccess.backgroundAggregateQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sort]
            ) { _, samples, error in
                resolve(Self.heatInputs(from: samples, unlessFailed: error))
            }
        }
    }

    /// The outdoor workouts as heat inputs (`heatInputs(from:)`); none when
    /// the app may not read workouts; nil (logged) for any other error.
    nonisolated static func heatInputs(from samples: [HKSample]?, unlessFailed error: (any Error)?) -> [HeatWorkoutInput]? {
        if let error, !answersAsNone(error) {
            debugLog("[TrainingHealthQueries] Heat workout query failed: \(error.localizedDescription)", level: .warning)
            return nil
        }
        return heatInputs(from: samples)
    }

    /// Ghost workouts (under a minute) and indoor sessions are dropped.
    nonisolated private static func heatInputs(from samples: [HKSample]?) -> [HeatWorkoutInput] {
        guard let workouts = samples as? [HKWorkout] else { return [] }
        return workouts.compactMap { workout -> HeatWorkoutInput? in
            let minutes = workout.duration / 60.0
            guard minutes >= 1.0, Self.isOutdoorWorkout(workout) else { return nil }
            return HeatWorkoutInput(
                date: workout.startDate,
                durationMinutes: minutes,
                weather: WorkoutWeatherSnapshot(healthKitMetadata: workout.metadata, observedAt: workout.startDate)
            )
        }
    }

    /// Whether a workout was done outdoors (and so could carry heat stress).
    nonisolated private static func isOutdoorWorkout(_ workout: HKWorkout) -> Bool {
        if let indoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool {
            return !indoor
        }
        // A swim records pool vs open water here, not in the indoor flag;
        // a pool swim is not outdoor heat exposure.
        if let location = workout.metadata?[HKMetadataKeySwimmingLocationType] as? NSNumber {
            return location.intValue == HKWorkoutSwimmingLocationType.openWater.rawValue
        }
        // No indoor flag — fall back to the activity type. Only types that
        // are normally done outdoors qualify; gym/studio types are excluded
        // so a hot-day strength session isn't counted as heat exposure.
        return outdoorCapableTypes.contains(workout.workoutActivityType)
    }

    nonisolated private static let outdoorCapableTypes: Set<HKWorkoutActivityType> = [
        .running, .walking, .hiking, .cycling, .crossCountrySkiing,
        .downhillSkiing, .snowboarding, .skatingSports, .paddleSports,
        .rowing, .golf, .tennis, .soccer, .americanFootball, .rugby,
        .baseball, .softball, .cricket, .hockey, .lacrosse, .trackAndField,
        .swimming, .surfingSports, .climbing, .equestrianSports
    ]
}
