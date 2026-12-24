import Foundation

/// A workout's best mean power over a fixed stretch of moving time (Coggan's
/// mean-maximal power), from the per-second power its samples carry. The FTP
/// estimate reads the 20-minute best (`FTPAutoEstimator`); the workout
/// summary and report show the 1-, 5- and 20-minute bests.
enum MeanMaximalPower {
    /// Share of a stretch's seconds that must carry a power reading.
    static let minimumCoverage = 0.9

    /// Best rolling mean power over `windowSeconds` of moving time, or nil
    /// when no stretch has enough power readings.
    static func best(_ samples: [WorkoutSample], windowSeconds: Int) -> Double? {
        best(perSecond: perSecondPower(samples), windowSeconds: windowSeconds)
    }

    static func best(perSecond: [Int?], windowSeconds window: Int) -> Double? {
        guard window > 0, perSecond.count >= window else { return nil }
        let minimumReadings = Int((Double(window) * minimumCoverage).rounded(.up))
        var rolling = RollingPower()
        var best: Double?
        for second in perSecond.indices {
            rolling.add(perSecond[second])
            if second >= window { rolling.remove(perSecond[second - window]) }
            guard second >= window - 1, rolling.readings >= minimumReadings else { continue }
            best = max(best ?? 0, rolling.mean)
        }
        return best
    }

    /// Power at each second of moving time (the samples' offsets), nil
    /// where no reading was taken. A 0 W reading (coasting, a stop at a
    /// crossing) is a reading and counts toward the mean: easing off is
    /// part of the effort. Only a missing reading (nil) is left out.
    static func perSecondPower(_ samples: [WorkoutSample]) -> [Int?] {
        let valid = samples.filter { $0.offsetSec >= 0 && $0.offsetSec < 24 * 3600 }
        guard let last = valid.map(\.offsetSec).max() else { return [] }
        var perSecond = [Int?](repeating: nil, count: last + 1)
        for sample in valid {
            if let watts = sample.powerWatts { perSecond[sample.offsetSec] = watts }
        }
        return perSecond
    }

    /// Running sum and count of the power readings inside the window.
    private struct RollingPower {
        private(set) var readings = 0
        private var sum = 0.0

        var mean: Double { readings > 0 ? sum / Double(readings) : 0 }

        mutating func add(_ watts: Int?) {
            guard let watts else { return }
            sum += Double(watts)
            readings += 1
        }

        mutating func remove(_ watts: Int?) {
            guard let watts else { return }
            sum -= Double(watts)
            readings -= 1
        }
    }
}

/// A workout's best 1-, 5- and 20-minute mean power, whole watts; nil for a
/// duration the workout had too little power data to fill.
struct BestPowerEfforts: Equatable, Sendable {
    let oneMinute: Int?
    let fiveMinutes: Int?
    let twentyMinutes: Int?

    var isEmpty: Bool { oneMinute == nil && fiveMinutes == nil && twentyMinutes == nil }

    init(oneMinute: Int?, fiveMinutes: Int?, twentyMinutes: Int?) {
        self.oneMinute = oneMinute
        self.fiveMinutes = fiveMinutes
        self.twentyMinutes = twentyMinutes
    }

    init(samples: [WorkoutSample]) {
        let perSecond = MeanMaximalPower.perSecondPower(samples)
        func watts(_ seconds: Int) -> Int? {
            MeanMaximalPower.best(perSecond: perSecond, windowSeconds: seconds).map { Int($0.rounded()) }
        }
        self.init(oneMinute: watts(60), fiveMinutes: watts(5 * 60), twentyMinutes: watts(20 * 60))
    }
}
