// A fixed-distance split of a GPS workout.

import Foundation

/// A split is a fixed-distance segment (typically 1 km or 1 mi) auto-emitted
/// during a GPS workout. Indoor sessions have no splits.
struct Split: Codable, Equatable {
    let index: Int                      // 1-based
    let distanceMeters: Double
    let durationSeconds: Double
    let averageHR: Double?
    let averagePaceSecPerKm: Double?
    let elevationGainMeters: Double?
    /// Avg α1 over the split window. `nil` for splits
    /// computed before this field was added (older sessions decode to
    /// `nil` via `decodeIfPresent` semantics) or for splits where no
    /// usable α1 samples landed in the window. The summary view shows
    /// the column only when the value is present.
    var averageAlpha1: Double?
}
