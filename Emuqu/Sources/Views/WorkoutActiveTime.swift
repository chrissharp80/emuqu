// Active (un-paused) workout time, the moving time every workout figure is
// measured on.

import CoreLocation
import SwiftUI

/// Active (un-paused) workout time for display: duration, average pace and
/// calories, the moving time every other workout figure is measured on
/// (`WorkoutMetadata.movingSeconds(wallClockDuration:)`, as
/// `HRVSession.activeWorkoutSeconds` reads it). A workout saved with its
/// active time (`WorkoutMetadata.activeSeconds`, the wall clock less the
/// pauses) shows that: its samples can stop while the phone is locked. One
/// saved before shows what it always did: the samples are stamped with the
/// recorder's clock, which stops while paused, so the last sample's offset
/// is the active time; with no samples, the wall-clock start → end less the
/// recorded pauses; with no workout metadata, the wall clock.
enum WorkoutActiveTime {
    static func seconds(metadata: WorkoutMetadata?, wallClock: TimeInterval?) -> TimeInterval? {
        guard let metadata else { return wallClock }
        return metadata.movingSeconds(wallClockDuration: wallClock)
    }
}
