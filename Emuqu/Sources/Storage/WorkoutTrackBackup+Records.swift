import CoreLocation
import Foundation

// The rows and payloads `WorkoutTrackBackup` writes and hands back, kept
// apart from the class that does the writing.

extension WorkoutTrackBackup {
    /// Compact, Codable, `Sendable` form of a `CLLocation`. Only the
    /// fields `WorkoutAnalyzer` actually consumes survive the round-trip.
    /// Speed and course are kept so auto-pause / GPS-derived pace can
    /// be re-derived during recovery. The Sendable conformance lets the
    /// caller hand a `[PersistedFix]` to a detached background task —
    /// `CLLocation` itself is non-Sendable in Swift 6.
    struct PersistedFix: Codable, Sendable {
        let timestamp: Date
        let latitude: Double
        let longitude: Double
        let altitude: Double
        let horizontalAccuracy: Double
        let verticalAccuracy: Double
        let speed: Double
        let course: Double
        /// Nil on a line written before it was kept.
        let speedAccuracy: Double?

        init(_ loc: CLLocation) {
            timestamp = loc.timestamp
            latitude = loc.coordinate.latitude
            longitude = loc.coordinate.longitude
            altitude = loc.altitude
            horizontalAccuracy = loc.horizontalAccuracy
            verticalAccuracy = loc.verticalAccuracy
            speed = loc.speed
            course = loc.course
            speedAccuracy = loc.speedAccuracy
        }

        var asCLLocation: CLLocation {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                altitude: altitude,
                horizontalAccuracy: horizontalAccuracy,
                verticalAccuracy: verticalAccuracy,
                course: course,
                speed: speed,
                timestamp: timestamp
            )
        }
    }

    /// In `_workout_baro.jsonl` the altitude has the climb made while paused
    /// taken out; in `_workout_sensorbaro.jsonl` it is the altimeter's own
    /// reading, that climb kept.
    struct PersistedBaro: Codable, Sendable {
        let timestamp: Date
        let altitudeMeters: Double
    }

    /// Header written once per session. Contains the bits not derivable
    /// from the JSONL streams.
    struct Header: Codable {
        let sessionId: UUID
        let sport: Sport
        let startDate: Date
        let createdAt: Date
        /// True when the backup marks the rows the pedometer measured
        /// (`_workout_pedometer.jsonl`); nil for a backup written before it
        /// did, whose rows are read as unmarked.
        var marksPedometerRows: Bool?
    }

    /// Hydrated payload returned to a recovery caller. Track is
    /// rehydrated to `CLLocation` so consumers (`WorkoutAnalyzer`,
    /// `RouteLibrary`) get the same type they'd see live; the rest
    /// stays in its persisted form.
    struct Recovered {
        let header: Header
        let track: [CLLocation]
        let samples: [WorkoutSample]
        /// Offsets of the rows whose heart rate came from Apple Health.
        let healthKitHROffsets: [Int]
        /// Offsets of the rows whose distance or pace the pedometer measured;
        /// nil when the backup does not mark them (`Header.marksPedometerRows`).
        var pedometerOffsets: [Int]?
        let barometricSamples: [PersistedBaro]
        /// The pauses and resumes, in the order they happened
        /// (`PauseTimeline.Event`).
        let pauseEvents: [PauseTimeline.Event]
        /// Every delivered fix and raw barometer reading (`appendSensorStreams`);
        /// empty for a backup written before they were kept.
        let sensorFixes: [PersistedFix]
        let sensorBarometer: [PersistedBaro]
        /// The surface, pack and poles chosen for it (`recordEffortTags`);
        /// nil when none were.
        let effortTags: WorkoutEffortTags?
    }
}
