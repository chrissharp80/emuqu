import Combine
import CoreLocation
import Foundation

/// Published motion / GPS / pedometer metrics for an active workout.
///
/// Separate from `WorkoutRecorder` so the workout live-view doesn't
/// re-render on HR beats just because distance ticks (and vice versa).
/// Without the split, every 1 Hz incremental tick invalidates the entire
/// recorder subscription; views that show only the map or only the stat
/// chips subscribe to this object alone.
///
/// Writers: the per-second tick (`WorkoutTicker.incrementalBackupTick`,
/// which reads `WorkoutLocationManager`, `WorkoutPedometer`, the foot pod
/// and the rower), `reset()` after a workout stops
/// (`resetRecorderStateAfterStop`), and the power / foot-pod fields cleared
/// at start. Back-compat forwarding on the recorder keeps
/// `recorder.distanceMeters` etc. working.
@Observable
@MainActor
final class WorkoutMotion {
    /// Cumulative distance in meters: the erg's on a rower, else the largest
    /// of the foot-pod, GPS and pedometer distances
    /// (`WorkoutDistanceSource.leading`).
    var distanceMeters: Double = 0

    /// The sensor `distanceMeters` came from; nil before any distance.
    @ObservationIgnored var distanceSource: WorkoutDistanceSource?

    /// Cumulative elevation gain in meters, from the barometer (GPS altitude
    /// only on a device without one).
    var elevationGainMeters: Double = 0

    /// Current GPS track — updated each tick so the live map view can
    /// draw the polyline without reaching through `locationManager`.
    var liveTrack: [CLLocation] = []

    /// Live step count from CMPedometer.
    var stepCount: Int = 0

    /// Current cadence in steps/min (foot pod when connected, else pedometer).
    var cadenceStepsPerMin: Double?

    /// Instantaneous running power in watts from the foot pod.
    var powerWatts: Int?

    /// Whether a foot pod is currently providing data (speed or power).
    var footPodActive: Bool = false

    /// Reset all motion metrics back to zero/nil state.
    func reset() {
        distanceMeters = 0
        distanceSource = nil
        elevationGainMeters = 0
        liveTrack = []
        stepCount = 0
        cadenceStepsPerMin = nil
        powerWatts = nil
        footPodActive = false
    }
}
