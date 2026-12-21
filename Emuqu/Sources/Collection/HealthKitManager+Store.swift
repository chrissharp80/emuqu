import Foundation
import HealthKit

// The names the per-domain query results go by on `HealthKitManager`.
// Authorization lives in `HealthKitAuthorization.swift`, the workout export
// backfill in `HealthKitBackfill.swift`.

extension HealthKitManager {
    // MARK: - Sleep Data

    typealias SleepTrendStats = Emuqu.SleepTrendStats

    // Sleep queries and HR-based estimation live in SleepHealthQueries*.swift;
    // trends, exports, and the sleep observer in HealthWriteAndObserve+Sleep.swift

    // MARK: - Training Load & Fitness Data

    typealias TrainingMetrics = Emuqu.TrainingMetrics

    typealias TrainingLoad = Emuqu.TrainingLoad

    // MARK: - Recovery Vitals

    typealias RecoveryVitals = Emuqu.RecoveryVitals

    // Recovery vitals fetch implementations live in VitalsHealthQueries.swift

    // Training load, workout queries, and VO2max fetch implementations live in
    // the TrainingHealthQueries*.swift files

    // SDNN export implementations live in HealthWriteAndObserve+HRV.swift

    // MARK: - Apple Health Export

    // exportHeartRate and exportRestingHeartRate live in HeartRateHealthQueries+Export.swift
    // exportHRV and removeExportedHRV live in HealthWriteAndObserve+HRV.swift
    // exportHeartRateSeries lives in HeartRateHealthQueries+Export.swift
    // exportSleepToHealthKit, deleteAllAppWrittenSleepSamples, and exportSessionMetrics
    // live in HealthWriteAndObserve+Sleep.swift

    // MARK: - Sleep Data Observer

    // start/stopObservingSleepData live in HealthWriteAndObserve+Sleep.swift

    // MARK: - Vitals Data Observer

    // start/stopObservingVitalsData live in VitalsHealthQueries+Observers.swift

    // MARK: - Errors

}

// MARK: - Type aliases
//
// The declarations live in `HealthDataTypes.swift`; these keep
// `HealthKitManager.WorkoutSummary` and friends resolving at every call site.

extension HealthKitManager {
    typealias WorkoutSummary = HealthWorkoutSummary
    typealias BiometricProfile = HealthBiometricProfile
    typealias HealthKitError = HealthStoreError
}
