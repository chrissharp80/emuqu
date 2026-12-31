import CoreLocation
import Foundation

// Finalize stage: the workout's sensor trace, and the surface remembered for
// where it started.

extension WorkoutFinalizer {
    /// Saves every fix and barometer reading the workout took up to its end
    /// (`WorkoutSensorTrace.recorded`), for outdoor sports. For a walk, hike
    /// or run, a surface chosen at the start is remembered for that place
    /// (`WorkoutSurfaceMemory`).
    func attachSensorTrace(to metadata: inout WorkoutMetadata, sport: Sport, startDate: Date, stopDate: Date) {
        guard sport.usesGPS, let location = recording.location else { return }
        metadata.sensorTrace = WorkoutSensorTrace.recorded(
            fixes: location.sensorFixes, barometer: location.sensorBarometer, start: startDate, end: stopDate
        )
        guard sport.takesEffortTags else { return }
        let start = Self.startCoordinate(of: location.sensorFixes, after: startDate)
        WorkoutSurfaceMemory.app.rememberChoice(in: metadata.effortTags, startingAt: start)
    }

    /// Where the workout started: the first fix of the workout placed within
    /// 100 m, never a cached fix from before it.
    nonisolated static func startCoordinate(of fixes: [WorkoutTrackBackup.PersistedFix], after start: Date) -> CLLocationCoordinate2D? {
        fixes.first { $0.timestamp >= start && $0.horizontalAccuracy > 0 && $0.horizontalAccuracy <= 100 }
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }
}
