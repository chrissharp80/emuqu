import Foundation

/// Writes a saved workout's active energy (`WorkoutMetadata.activeKilocalories`)
/// once the body weight in effect on its date is known, off the Stop path:
/// End saves the workout without it, as a heart-rate recovery capture is
/// written back after the save. Apple Health's body-mass history is read only
/// without a Settings weight; when that read goes unanswered nothing is
/// written, and the workout's calories stay those of its samples at the
/// Settings weight.
enum WorkoutEnergyWriteBack {
    /// What the write-back needs, taken at Stop.
    struct Job: Sendable {
        let sessionId: UUID
        let startDate: Date
        /// The Settings weights the VO2max estimate keeps, the current one
        /// dated as it dates a new one (`VO2MaxCoordinator.dateTypedWeight`).
        let settingsWeights: [VO2DatedValue]
    }

    static func job(for session: HRVSession, settings: UserSettings) -> Job {
        var estimate = settings.vo2MaxEstimate
        VO2MaxCoordinator.dateTypedWeight(settings.bodyWeightKg, in: &estimate, now: session.startDate)
        return Job(sessionId: session.id, startDate: session.startDate, settingsWeights: estimate.typedWeights)
    }

    /// Reads Apple Health when the job has no Settings weights, then writes.
    /// True when the energy was written.
    static func run(_ job: Job, readAppleHealth: @Sendable () async -> [VO2DatedValue]?, archive: SessionArchive) async -> Bool {
        let appleHealth = job.settingsWeights.isEmpty ? await readAppleHealth() : []
        guard let kg = BodyWeightInEffect.savedWeight(on: job.startDate, settings: job.settingsWeights, appleHealth: appleHealth) else {
            debugLog("[WorkoutEnergyWriteBack] Apple Health body mass unanswered — workout \(job.sessionId.uuidString.prefix(8)) left without saved energy")
            return false
        }
        return write(bodyWeightKg: kg, sessionId: job.sessionId, archive: archive)
    }

    /// Stores the energy at `bodyWeightKg` on the archived copy, in place, and
    /// sets the stored snapshot's calories to it. A copy that already has its
    /// energy, has no METs or is not in the archive is left as it is.
    static func write(bodyWeightKg: Double, sessionId: UUID, archive: SessionArchive) -> Bool {
        guard archive.store.exists(sessionId) else { return false }
        do {
            return try archive.updateIfChanged(sessionId) { applyEnergy(bodyWeightKg: bodyWeightKg, to: &$0) }
        } catch {
            debugLog("[WorkoutEnergyWriteBack] archive update failed for \(sessionId.uuidString.prefix(8)): \(error)", level: .warning)
            return false
        }
    }

    /// Sets the energy on `session`; false when there is nothing to set.
    static func applyEnergy(bodyWeightKg: Double, to session: inout HRVSession) -> Bool {
        guard let metadata = session.workoutMetadata, metadata.activeKilocalories == nil,
              let kcal = WorkoutEnergy.savedKilocalories(of: metadata, bodyWeightKg: bodyWeightKg) else { return false }
        session.workoutMetadata?.activeKilocalories = kcal
        session.workoutMetadata?.analysisSnapshot = metadata.analysisSnapshot?.withActiveEnergy(kcal)
        return true
    }
}
