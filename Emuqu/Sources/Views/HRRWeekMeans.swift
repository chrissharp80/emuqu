// The seven-day mean one-minute heart rate recovery, from Stop and from the peak.

import Charts
import CoreLocation
import MapKit
import SwiftUI

/// The mean 1-minute HRR drop over the last 7 days, measured from Stop and
/// from the peak, so the tile shows the reference Settings has now
/// (`UserSettings.hrrBaseline`) without decrypting the week again. Each mean
/// takes only the workouts that hold a drop from its reference
/// (`HRRSample.drop(from:)`): every workout holds one from Stop, only those
/// recorded since the peak was stored hold one from the peak.
struct HRRWeekMeans: Equatable {
    var fromStop: Double?
    var fromPeak: Double?

    init(fromStop: Double? = nil, fromPeak: Double? = nil) {
        self.fromStop = fromStop
        self.fromPeak = fromPeak
    }

    init(oneMinuteReadings readings: [HRRSample]) {
        self.init(
            fromStop: Self.mean(readings.compactMap { $0.drop(from: .stop) }),
            fromPeak: Self.mean(readings.compactMap { $0.drop(from: .peak) })
        )
    }

    func mean(from baseline: HRRBaseline) -> Double? {
        baseline == .peak ? fromPeak : fromStop
    }

    private static func mean(_ drops: [Int]) -> Double? {
        drops.isEmpty ? nil : Double(drops.reduce(0, +)) / Double(drops.count)
    }
}
