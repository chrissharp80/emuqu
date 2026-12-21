import Foundation

/// Writes a saved workout's active energy (`WorkoutMetadata.activeKilocalories`)
/// once the body weight in effect on its date is known, off the Stop path:
/// End saves the workout without it, as a heart-rate recovery capture is
/// written back after the save. Apple Health's body-mass history is read only
/// without a Settings weight; when that read goes unanswered nothing is
/// written, and the workout's calories stay those of its samples at the
/// Settings weight. The workout records whether the weight rests on Apple
/// Health (`WorkoutMetadata.bodyWeightFromAppleHealth`), so the energy stays
/// off iCloud and away from a provider that may train on its input then.
enum WorkoutEnergyWriteBack {
    /// What the write-back needs, taken at Stop.
    struct Job: Sendable {
        let sessionId: UUID
        let startDate: Date
        /// The Settings weights the VO2max estimate keeps, the current one
        /// dated and marked as it dates a new one
        /// (`VO2MaxCoordinator.dateTypedWeight`).
        let settingsWeights: [VO2SettingsWeight]
    }

    static func job(for session: HRVSession, settings: UserSettings) -> Job {
        Job(sessionId: session.id, startDate: session.startDate, settingsWeights: settingsWeights(settings, datingCurrentOn: session.startDate))
    }

    /// The Settings weights the VO2max estimate keeps, with the current
    /// Settings weight dated on `date` when the estimate has not dated it
    /// yet (`VO2MaxCoordinator.dateTypedWeight`). At Stop that is the
    /// workout's start; for an older workout, the time it is read.
    static func settingsWeights(_ settings: UserSettings, datingCurrentOn date: Date) -> [VO2SettingsWeight] {
        var estimate = settings.vo2MaxEstimate
        VO2MaxCoordinator.dateTypedWeight(settings.bodyWeightKg, filledFromAppleHealth: settings.bodyWeightIsFromHealth, in: &estimate, now: date)
        return estimate.typedWeights
    }

    /// Reads Apple Health when the job has no Settings weights, then writes.
    /// True when the energy was written.
    static func run(_ job: Job, readAppleHealth: @Sendable () async -> [VO2DatedValue]?, archive: SessionArchive) async -> Bool {
        let appleHealth = job.settingsWeights.isEmpty ? await readAppleHealth() : []
        guard let weight = BodyWeightInEffect.savedWeight(on: job.startDate, settings: job.settingsWeights, appleHealth: appleHealth) else {
            debugLog("[WorkoutEnergyWriteBack] Apple Health body mass unanswered — workout \(job.sessionId.uuidString.prefix(8)) left without saved energy")
            return false
        }
        return write(weight, sessionId: job.sessionId, archive: archive)
    }

    /// Stores the energy at `weight` on the archived copy, in place, sets the
    /// stored snapshot's calories to it and records whether the weight rests
    /// on Apple Health. A copy that already has its energy, has no METs or is
    /// not in the archive is left as it is.
    static func write(_ weight: BodyWeightInEffect.SavedWeight, sessionId: UUID, archive: SessionArchive) -> Bool {
        guard archive.store.exists(sessionId) else { return false }
        do {
            return try archive.updateIfChanged(sessionId) { applyEnergy(weight, to: &$0) }
        } catch {
            debugLog("[WorkoutEnergyWriteBack] archive update failed for \(sessionId.uuidString.prefix(8)): \(error)", level: .warning)
            return false
        }
    }

    /// Sets the energy on `session`, with the mark of the weight it was
    /// worked out at; false when there is nothing to set.
    static func applyEnergy(_ weight: BodyWeightInEffect.SavedWeight, to session: inout HRVSession) -> Bool {
        guard let metadata = session.workoutMetadata, metadata.activeKilocalories == nil,
              let kcal = WorkoutEnergy.savedKilocalories(of: metadata, bodyWeightKg: weight.kg) else { return false }
        session.workoutMetadata?.activeKilocalories = kcal
        session.workoutMetadata?.analysisSnapshot = metadata.analysisSnapshot?.withActiveEnergy(kcal)
        session.workoutMetadata?.recordEnergyWeight(fromAppleHealth: weight.restsOnAppleHealth)
        return true
    }
}
