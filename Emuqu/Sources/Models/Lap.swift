// A user- or interval-triggered lap of a workout, kept so stored laps decode.

import Foundation

/// A lap: a user- or interval-triggered segment (not distance-based). The
/// recorder does not create laps today; the type is kept so `laps` stored by
/// another build still decodes, and the iCloud copy strips its heart rate.
struct Lap: Codable, Equatable {
    let index: Int
    let startOffsetSec: Double          // from session start
    let endOffsetSec: Double
    let distanceMeters: Double?
    let averageHR: Double?
    let maxHR: Double?
    let averagePaceSecPerKm: Double?
}
