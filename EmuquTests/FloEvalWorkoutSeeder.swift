// A dataset workout as an archived workout session.

@testable import Emuqu
import Foundation

/// A dataset workout as an archived workout session.
@MainActor
enum FloEvalWorkoutSeeder {
    static func workout(_ workout: FloEvalDataset.Workout) throws -> FloEvalSeeder.Item {
        let start = try FloEvalSeeder.instant(workout.startLocal)
        let duration = Double(workout.durationS)
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(duration)
        session.state = .complete
        session.notes = workout.notes
        session.analysisResult = FloEvalSeeder.analysis(rmssd: 0, sdnn: 0, meanHR: workout.avgHrBpm, at: start)
        session.workoutMetadata = try metadata(workout, start: start)
        return FloEvalSeeder.Item(availableAt: start.addingTimeInterval(duration), session: session)
    }

    private static func metadata(_ workout: FloEvalDataset.Workout, start: Date) throws -> WorkoutMetadata {
        var meta = WorkoutMetadata(sport: sport(workout))
        meta.distanceMeters = workout.distanceKm.map { $0 * 1000 }
        meta.elevationGainMeters = workout.elevationGainM
        meta.activeSeconds = Double(workout.durationS)
        meta.splits = workout.splits.isEmpty ? nil : workout.splits.map(split)
        meta.samples = samples(workout)
        meta.hrrSamples = recovery(workout)
        meta.weatherSnapshot = workout.weather.map { weather($0, at: start) }
        meta.workoutFeeling = workout.feeling15
        meta.luciaTRIMP = workout.trainingLoad
        meta.averageSplitSecPer500m = workout.avgPaceSPer500m
        return meta
    }

    private static func sport(_ workout: FloEvalDataset.Workout) -> Sport {
        switch workout.type {
        case "walk": .walk
        case "ride": workout.indoor ? .indoorBike : .bike
        case "row": .row
        default: workout.indoor ? .treadmill : .run
        }
    }

    private static func split(_ split: FloEvalDataset.WorkoutSplit) -> Split {
        Split(
            index: split.split, distanceMeters: split.distanceKm * 1000, durationSeconds: split.durationS,
            averageHR: split.avgHrBpm, averagePaceSecPerKm: split.paceSPerKm, elevationGainMeters: nil
        )
    }

    /// One sample every ten seconds at the average heart rate, distance
    /// growing evenly, with the workout's maximum at two thirds of the way.
    private static func samples(_ workout: FloEvalDataset.Workout) -> [WorkoutSample] {
        let offsets = Array(stride(from: 0, through: workout.durationS, by: 10))
        let peakAt = offsets.isEmpty ? 0 : offsets[offsets.count * 2 / 3]
        let metres = (workout.distanceKm ?? 0) * 1000
        return offsets.map { offset in
            let heartRate = offset == peakAt ? workout.maxHrBpm : workout.avgHrBpm
            let covered = metres * Double(offset) / Double(max(workout.durationS, 1))
            return WorkoutSample(offsetSec: offset, heartRate: Int(heartRate.rounded()), distanceMeters: metres > 0 ? covered : nil)
        }
    }

    private static func recovery(_ workout: FloEvalDataset.Workout) -> [HRRSample]? {
        guard let stop = workout.hrAtStopBpm, let drop = workout.hrr60sBpm else { return nil }
        return [HRRSample(offsetSec: 60, hr: stop - drop, drop: drop, peakHR: stop, provenance: .strap)]
    }

    private static func weather(_ weather: FloEvalDataset.Weather, at date: Date) -> WorkoutWeatherSnapshot {
        WorkoutWeatherSnapshot(
            temperatureC: weather.tempC, apparentTemperatureC: nil, relativeHumidityPercent: 50,
            windKMH: weather.windKmh, conditions: weather.conditions, observedAt: date, backfilled: false
        )
    }
}
