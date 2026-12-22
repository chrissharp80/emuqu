import Foundation

/// The figures worked out from the user's profile that the iCloud upload
/// leaves out when they rest on Apple Health
/// (`CloudSessionPayload.withoutProfileFigures`), worked out again on a
/// device that pulled the workout from iCloud: the time in each heart-rate
/// zone, the dominant zone, the AI snapshot's max heart rate, and the active
/// energy with the snapshot's calories. Apple's App Review Guidelines
/// (5.1.3(ii)) do not let an app keep personal health information in iCloud,
/// so these come from this device's own settings and Apple Health, as Stop
/// works them out (`WorkoutFinalizer`, `WorkoutEnergyWriteBack`).
///
/// Only a figure the copy lacks is worked out, and only where the upload
/// would have left it out: zones on a workout with none whose heart rate is
/// all the strap's (`healthKitHROffsets` empty), energy on one with none and
/// no row whose METs may be banded from the pedometer's pace
/// (`pedometerRows`), whose motion readings stay on the device that recorded
/// it.
enum WorkoutProfileFiguresRestore {
    /// What restoring one workout's zones did.
    enum ZonesOutcome: Equatable, Sendable {
        case restored
        /// Nothing to work out, or the copy is not one the upload stripped.
        case notNeeded
        /// This device's settings hold neither a max heart rate the app
        /// accepts nor a birthday yet, so the max would be a default, not the
        /// user's.
        case waitingForProfile
    }

    /// What a pass does with one queued workout, from what the archive read
    /// found (`step(for:settings:)`).
    enum Step {
        /// Nothing left to wait for: the figures are in place or not
        /// needed, or the archive no longer holds the workout.
        case settled
        /// Kept queued without writing: the archive could not be read (a
        /// file written while the phone was locked reads after unlock), or
        /// only the zones are missing and this device has no profile yet.
        case waiting
        /// Work the missing figures out on this copy.
        case restore(HRVSession)
    }

    /// The step for a workout the archive read as `read`. A read that
    /// failed waits: it is not an answer that the workout is gone.
    static func step(for read: ArchivedSessionRead, settings: UserSettings) -> Step {
        switch read {
        case .notArchived: return .settled
        case .unreadable: return .waiting
        case let .stored(session):
            let zones = needsZones(session)
            let energy = needsEnergy(session)
            guard zones || energy else { return .settled }
            return !energy && !hasProfile(settings) ? .waiting : .restore(session)
        }
    }

    /// Whether `settings` hold a max heart rate the app accepts or a
    /// birthday, so the max is the user's, not a default.
    static func hasProfile(_ settings: UserSettings) -> Bool {
        (settings.maxHR ?? 0) >= MaxHeartRate.minimumUserEntered || settings.birthday != nil
    }

    /// Whether `session` lacks the zone figures the upload leaves out.
    static func needsZones(_ session: HRVSession) -> Bool {
        guard let metadata = session.workoutMetadata, let snapshot = metadata.analysisSnapshot else { return false }
        return snapshot.hrZoneSeconds == nil
            && metadata.maxHeartRateFromAppleHealth != false
            && (metadata.healthKitHROffsets ?? []).isEmpty
            && (metadata.samples ?? []).contains { $0.heartRate != nil }
    }

    /// Whether `session` lacks the energy the upload leaves out and can have
    /// it worked out again here.
    static func needsEnergy(_ session: HRVSession) -> Bool {
        guard let metadata = session.workoutMetadata else { return false }
        return metadata.activeKilocalories == nil
            && metadata.analysisSnapshot?.estimatedTotalCalories == nil
            && metadata.bodyWeightFromAppleHealth != false
            && metadata.pedometerRows.isEmpty
    }

    /// Works out the zones and the AI snapshot's max heart rate from
    /// `settings`, at the max in effect on the workout's date, and records
    /// whether that max rests on Apple Health on that date.
    static func restoreZones(on session: inout HRVSession, settings: UserSettings) -> ZonesOutcome {
        guard needsZones(session), var metadata = session.workoutMetadata else { return .notNeeded }
        guard hasProfile(settings) else { return .waitingForProfile }
        let maxHR = maxHeartRate(settings, on: session.startDate)
        let zones = WorkoutAnalysisSnapshotBuilder.heartRateZones(samples: metadata.samples ?? [], userMaxHR: maxHR)
        guard zones.seconds != nil else { return .notNeeded }
        metadata.analysisSnapshot = metadata.analysisSnapshot?.withHeartRateZones(zones)
        metadata.maxHeartRateFromAppleHealth = maxHeartRate(settings.withoutHealthFilledProfile(), on: session.startDate) != maxHR
        session.workoutMetadata = metadata
        if session.aiContext != nil, session.aiContext?[HealthDataShaping.maxHeartRateContextKey] == nil {
            session.aiContext?[HealthDataShaping.maxHeartRateContextKey] = String(maxHR)
        }
        return .restored
    }

    /// The max heart rate `settings` give on `date`.
    static func maxHeartRate(_ settings: UserSettings, on date: Date) -> Int {
        MaxHeartRate.effective(userEntered: settings.maxHR, birthday: settings.birthday, reference: date, calendar: .current)
    }

    /// Sets the energy at `weight` with its mark, as Stop's write-back does
    /// (`WorkoutEnergyWriteBack.applyEnergy`), and the snapshot's calories
    /// and calorie rate over the workout's active time, which the upload
    /// left out; false when there is nothing to set.
    static func restoreEnergy(_ weight: BodyWeightInEffect.SavedWeight, on session: inout HRVSession) -> Bool {
        guard needsEnergy(session), WorkoutEnergyWriteBack.applyEnergy(weight, to: &session),
              let kcal = session.workoutMetadata?.activeKilocalories else { return false }
        let activeSeconds = session.activeWorkoutSeconds ?? 0
        let snapshot = session.workoutMetadata?.analysisSnapshot?.withCalories(kcal, durationSec: activeSeconds)
        session.workoutMetadata?.analysisSnapshot = snapshot
        return true
    }
}
