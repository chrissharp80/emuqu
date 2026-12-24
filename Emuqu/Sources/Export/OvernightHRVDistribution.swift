import Foundation

/// The spread of RMSSD across a night's sleep period, from the rolling
/// windows the Overnight screen searches for its peak (`OvernightPeakHRV`:
/// 300 beats, one every 30), and where another RMSSD sits in it. Lets a
/// reader tell a night that was high throughout from one high stretch.
struct OvernightHRVDistribution: Equatable, Sendable {
    let rmssdWindowCount: Int
    let medianRMSSD: Double
    /// 25th and 75th percentiles, linearly interpolated.
    let lowerQuartileRMSSD: Double
    let upperQuartileRMSSD: Double
    let highestRMSSD: Double
    /// The windows' RMSSD values, ascending.
    private let ascendingWindowRMSSD: [Double]

    /// Fewer windows than this give no distribution: too few for quartiles.
    static let minimumRMSSDWindows = 4

    /// The samples centred inside the sleep period; nil when fewer than
    /// `minimumRMSSDWindows` are.
    static func rmssdSpreadAcrossSleep(
        from samples: [OvernightPeakHRV.Sample], sleepWindowMs: (start: Int64, end: Int64)
    ) -> OvernightHRVDistribution? {
        let sleepPeriod = sleepWindowMs.start ... max(sleepWindowMs.start, sleepWindowMs.end)
        let values = samples
            .filter { sleepPeriod.contains($0.timeMs) }
            .map(\.rmssd)
            .filter(\.isFinite)
            .sorted()
        guard values.count >= minimumRMSSDWindows, let last = values.last else { return nil }
        return OvernightHRVDistribution(
            rmssdWindowCount: values.count,
            medianRMSSD: interpolatedQuantile(values, 0.5),
            lowerQuartileRMSSD: interpolatedQuantile(values, 0.25),
            upperQuartileRMSSD: interpolatedQuantile(values, 0.75),
            highestRMSSD: last,
            ascendingWindowRMSSD: values
        )
    }

    /// The whole percent of the night's windows whose RMSSD is below `rmssd`.
    func percentOfWindowsBelow(_ rmssd: Double) -> Int {
        let below = ascendingWindowRMSSD.prefix { $0 < rmssd }.count
        return Int((Double(below) / Double(rmssdWindowCount) * 100).rounded(.down))
    }

    /// The `q` quantile of ascending `values`, interpolated between the two
    /// nearest ranks.
    static func interpolatedQuantile(_ values: [Double], _ q: Double) -> Double {
        let position = q * Double(values.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, values.count - 1)
        let fraction = position - Double(lower)
        return values[lower] + (values[upper] - values[lower]) * fraction
    }
}
