// Workout recording limits: accidental starts, pauses, the Watch clock and route coaching.

import Foundation

enum WorkoutConstants {
    /// Active seconds from which a workout is always saved
    /// (`WorkoutAccidentalStart`).
    static let accidentalStartMaxActiveSec: TimeInterval = 60
    /// The open pause's motion readings kept, oldest dropped first.
    static let maxPausedReadings = 300
    /// How far the Watch's clock may run behind the phone's for a tap
    /// stamped just before a change (an auto-resume, say) to still count as
    /// made after it. A paired Watch takes its time from the phone, so they
    /// differ by well under a second; a control sent longer before the
    /// change than this was answered by it.
    static let watchClockTolerance: TimeInterval = 2
    /// How far along the route a named turn may sit from the turn it names.
    static let turnNameMatchMeters: Double = 30
    /// A lookup of a route's street names that found none (no road data
    /// reachable yet) is tried again after this long.
    static let turnNameRetrySec: TimeInterval = 120
    /// Turns ahead given to the coach.
    static let turnsAheadLimit = 5
    /// Climbs ahead given to the coach; most loops have one to three.
    static let climbsAheadLimit = 5
    /// After a pause-event write to the crash backup failed (full disk, an
    /// I/O error), the next attempt waits this long, so a disk that keeps
    /// failing is not tried and logged every second.
    static let failedBackupWriteRetrySec: TimeInterval = 10
}
