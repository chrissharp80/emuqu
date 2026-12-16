import Foundation

/// The statistics `data_query` adds to SQLite: median, sample standard
/// deviation, percentile and a least-squares line. SQLite has none of them
/// built in, and models are poor at doing this arithmetic over lists of
/// numbers themselves, so the database computes them.
enum DataQueryMath {
    /// A least-squares line y = intercept + slope · x, and how much of y's
    /// spread it explains (r², 0–1).
    struct Line: Equatable {
        let slope: Double
        let intercept: Double
        let rSquared: Double
    }

    /// The middle value, or the mean of the two middle values; nil when empty.
    static func median(_ values: [Double]) -> Double? {
        percentile(values, at: 50)
    }

    /// Sample standard deviation (n − 1); nil below two values.
    static func sampleStandardDeviation(_ values: [Double]) -> Double? {
        guard values.count > 1 else { return nil }
        let mean = values.reduce(0, +) / Double(values.count)
        let squares = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (squares / Double(values.count - 1)).squareRoot()
    }

    /// The `percent`th percentile (0–100) by linear interpolation between
    /// the closest ranks; nil when empty or `percent` is outside 0–100.
    static func percentile(_ values: [Double], at percent: Double) -> Double? {
        guard !values.isEmpty, (0 ... 100).contains(percent) else { return nil }
        let sorted = values.sorted()
        let rank = percent / 100 * Double(sorted.count - 1)
        let lower = Int(rank.rounded(.down))
        let upper = min(lower + 1, sorted.count - 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (rank - Double(lower))
    }

    /// The least-squares line through the (x, y) pairs; nil below two pairs
    /// or when every x is the same.
    static func line(x xs: [Double], y ys: [Double]) -> Line? {
        guard xs.count == ys.count, xs.count > 1 else { return nil }
        let meanX = xs.reduce(0, +) / Double(xs.count)
        let meanY = ys.reduce(0, +) / Double(ys.count)
        let sxx = xs.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard sxx > 0 else { return nil }
        let sxy = zip(xs, ys).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let syy = ys.reduce(0) { $0 + ($1 - meanY) * ($1 - meanY) }
        let slope = sxy / sxx
        let rSquared = syy > 0 ? (sxy * sxy) / (sxx * syy) : 1
        return Line(slope: slope, intercept: meanY - slope * meanX, rSquared: rSquared)
    }
}
