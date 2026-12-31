// The track and barometer rows handed to the crash backup each tick.

import CoreLocation
import Foundation

/// The track and barometer rows the crash backup is handed each tick, kept
/// between ticks and extended by the fixes and samples that arrived since:
/// mapping the whole growing arrays every second copied them every second.
/// Rebuilt for a new session, or when either source shrank (reset).
struct TrackBackupRows {
    private(set) var sessionId: UUID?
    private(set) var fixes: [WorkoutTrackBackup.PersistedFix] = []
    private(set) var baro: [WorkoutTrackBackup.PersistedBaro] = []

    init(sessionId: UUID? = nil) {
        self.sessionId = sessionId
    }

    mutating func sync(sessionId: UUID, track: [CLLocation], baro samples: [(timestamp: Date, altitudeMeters: Double)]) {
        if self.sessionId != sessionId || fixes.count > track.count || baro.count > samples.count {
            self = TrackBackupRows(sessionId: sessionId)
        }
        fixes.append(contentsOf: track[fixes.count...].map(WorkoutTrackBackup.PersistedFix.init))
        baro.append(contentsOf: samples[baro.count...].map {
            WorkoutTrackBackup.PersistedBaro(timestamp: $0.timestamp, altitudeMeters: $0.altitudeMeters)
        })
    }
}
