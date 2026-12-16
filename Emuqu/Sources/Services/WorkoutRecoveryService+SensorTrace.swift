import CoreLocation
import Foundation

// The sensor trace and effort tags of a rebuilt workout.

extension WorkoutRecoveryService {
    /// For an outdoor sport, the trace the rebuild keeps (`sensorTrace`);
    /// for a walk, hike or run, the tags the crash backup kept, and a chosen
    /// surface is remembered for the place
    /// it started, as a live finalize does. The archived copy's own tags,
    /// which the user may have edited, replace these later (`carryForward`).
    static func attachSensorTrace(to metadata: inout WorkoutMetadata, prepared: Prepared, recovered: RecoveredWorkout) {
        guard recovered.sport.usesGPS else { return }
        metadata.sensorTrace = sensorTrace(prepared, recovered: recovered)
        guard recovered.sport.takesEffortTags else { return }
        if metadata.effortTags == nil { metadata.effortTags = prepared.workoutRecord?.effortTags }
        let start = WorkoutFinalizer.startCoordinate(of: prepared.workoutRecord?.sensorFixes ?? [], after: recovered.startDate)
        WorkoutSurfaceMemory.app.rememberChoice(in: metadata.effortTags, startingAt: start)
    }

    /// Every fix and raw barometer reading the crash backup holds up to the
    /// rebuild's end; once the backups are gone (a trim of a saved workout),
    /// the archived copy's trace cut to that end, when the rebuild starts
    /// where it did. Nil for a backup written before the trace was kept.
    static func sensorTrace(_ prepared: Prepared, recovered: RecoveredWorkout) -> WorkoutSensorTrace? {
        if let record = prepared.workoutRecord, !(record.sensorFixes.isEmpty && record.sensorBarometer.isEmpty) {
            return WorkoutSensorTrace.recorded(
                fixes: record.sensorFixes, barometer: record.sensorBarometer,
                start: recovered.startDate, end: recovered.endDate
            )
        }
        guard let archived = prepared.existingSession,
              abs(archived.startDate.timeIntervalSince(recovered.startDate)) < 1 else { return nil }
        return archived.workoutMetadata?.sensorTrace?.through(seconds: recovered.endDate.timeIntervalSince(archived.startDate))
    }
}
