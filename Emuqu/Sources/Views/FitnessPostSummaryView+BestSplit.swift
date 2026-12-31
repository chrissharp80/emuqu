// The fastest full split, as the summary's headline pace shows it.

import CoreLocation
import MapKit
import SwiftUI

extension FitnessPostSummaryView {
    /// The fastest full split of the splits the splits card shows
    /// (`cachedSplits`, already resolved to the user's unit), labelled with
    /// that one unit. A partial split (under 90 % of the bucket — the tail of
    /// the workout) can't win, and its row-by-row length never picks the unit.
    var bestSplitDisplay: (pace: String, caption: String)? {
        guard let resolved = cachedSplits, resolved.splits.count >= 2 else { return nil }
        let bucket = resolved.isMile ? UnitConstants.metersPerMile : 1_000.0
        let fastest = resolved.splits
            .filter { $0.distanceMeters >= 0.9 * bucket && ($0.averagePaceSecPerKm ?? 0) > 0 }
            .min { ($0.averagePaceSecPerKm ?? 0) < ($1.averagePaceSecPerKm ?? 0) }
        guard let fastest, let pace = fastest.averagePaceSecPerKm,
              let paceStr = units.formatPace(secondsPerMeter: pace / 1_000)
        else { return nil }
        let unitLabel = LocalizedUnit.symbol(resolved.isMile ? UnitLength.miles : UnitLength.kilometers)
        let hrPart = fastest.averageHR.map { " · " + String(localized: "\(Int($0.rounded())) bpm", bundle: LanguageManager.appBundle) } ?? ""
        return (pace: paceStr, caption: "\(unitLabel) \(fastest.index)\(hrPart)")
    }
}
