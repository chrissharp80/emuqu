import Foundation

/// The solve and the outcome checks of sections 9.2 and 9.3 for a workout
/// with enough compared blocks.
struct VO2WorkoutSolve: Sendable {
    let model: VO2HeartRateModel
    let comparisons: [VO2Comparison]
    let prior: VO2Prior

    static let mismatchSpread = 8.0
    static let bigMiss = 12.0
    static let worstBigMissShare = 0.25
    static let worstBandMiss = 8.0
    static let minimumBandBlocks = 10
    static let worstDayOffset = 14.0
    /// Below −2, −2 to 2, above 2 to 8, above 8 percent: each grade in one band.
    static func gradeBand(_ grade: Double) -> Int {
        if grade < -2 { return 0 }
        if grade <= 2 { return 1 }
        return grade <= 8 ? 2 : 3
    }

    func run(into partial: VO2WorkoutResult) -> VO2WorkoutResult {
        var result = partial
        result.comparisons = comparisons
        guard let precision = VO2Linear.inverse(prior.covariance) else { result.outcome = .solverFailure; return result }
        result.missRatio = VO2MissEstimate(model: model, comparisons: comparisons, prior: prior).ratio(correlation: VO2WorkoutUpdater.startingCorrelation)
        let first = solve(precision: precision, correlation: VO2WorkoutUpdater.startingCorrelation)
        let solution = refitIfCorrelated(first, precision: precision)
        result.solution = solution
        result.residuals = bpmResiduals(solution.params)
        result.outcome = outcome(solution, residuals: result.residuals)
        return result
    }

    private func solve(precision: VO2Matrix, correlation: Double) -> VO2Solution {
        let fit = VO2WorkoutFit(model: model, comparisons: comparisons, priorMean: prior.mean, priorPrecision: precision, correlation: correlation)
        return VO2Solver(fit: fit).solve()
    }

    /// After the first solve, the lag-1 correlation of residuals between
    /// neighbouring compared blocks; above 0.80 with 30 pairs, solve again.
    private func refitIfCorrelated(_ first: VO2Solution, precision: VO2Matrix) -> VO2Solution {
        let standardized = zip(bpmResiduals(first.params), comparisons).map { $0 / $1.sigma }
        let pairs = comparisons.indices.dropFirst().filter { comparisons[$0].block - comparisons[$0 - 1].block == 1 }
        guard pairs.count >= VO2WorkoutUpdater.minimumCorrelationPairs else { return first }
        let measured = VO2Statistics.correlation(pairs.map { standardized[$0 - 1] }, pairs.map { standardized[$0] })
        guard measured > VO2WorkoutUpdater.correlationRefitThreshold else { return first }
        return solve(precision: precision, correlation: min(measured, VO2WorkoutUpdater.largestCorrelation))
    }

    func bpmResiduals(_ params: VO2Vector) -> [Double] {
        let fit = VO2WorkoutFit(model: model, comparisons: comparisons, priorMean: prior.mean, priorPrecision: .identity(0), correlation: 0)
        return zip(comparisons, fit.predictions(params)).map { $0.measured - $1 }
    }

    /// Checked in order: solver failure, does not match, used.
    func outcome(_ solution: VO2Solution, residuals: [Double]) -> VO2WorkoutOutcome {
        let vAtLimit = solution.paramsAtLimit.contains(.logVO2max)
        if !solution.converged || vAtLimit || !solution.isCovariancePositiveDefinite { return .solverFailure }
        return doesNotMatch(solution, residuals: residuals) ? .doesNotMatch : .used
    }

    private func doesNotMatch(_ solution: VO2Solution, residuals: [Double]) -> Bool {
        let spread = 1.48 * VO2Statistics.median(residuals.map(abs))
        let bigMisses = Double(residuals.filter { abs($0) > Self.bigMiss }.count) / Double(max(residuals.count, 1))
        let dayOffset = abs(solution.params[.dayOffset])
        return spread > Self.mismatchSpread || bigMisses > Self.worstBigMissShare || hasBiasedGradeBand(residuals)
            || dayOffset > Self.worstDayOffset || solution.paramsAtLimit.count >= 2
    }

    private func hasBiasedGradeBand(_ residuals: [Double]) -> Bool {
        (0 ..< 4).contains { band in
            let inBand = comparisons.indices.filter { Self.gradeBand(comparisons[$0].meanGrade) == band }
            guard inBand.count >= Self.minimumBandBlocks else { return false }
            return abs(inBand.map { residuals[$0] }.reduce(0, +) / Double(inBand.count)) > Self.worstBandMiss
        }
    }
}

/// Section 13: the miss the app expected before fitting a workout, and the
/// miss it got, as d̄²/E.
struct VO2MissEstimate: Sendable {
    let model: VO2HeartRateModel
    let comparisons: [VO2Comparison]
    let prior: VO2Prior

    func ratio(correlation: Double) -> Double? {
        let unscaled = comparisons.map { comparison -> VO2Comparison in
            var copy = comparison
            copy.sigma = 1
            return copy
        }
        let fit = VO2WorkoutFit(model: model, comparisons: unscaled, priorMean: prior.mean, priorPrecision: .identity(0), correlation: 0)
        let misses = zip(comparisons, fit.predictions(prior.mean)).map { $0.measured - $1 }
        let averageMiss = misses.reduce(0, +) / Double(misses.count)
        let gradient = averageGradient(fit)
        let count = Double(comparisons.count)
        let effective = max(1, count * (1 - correlation) / (1 + correlation))
        let noise = comparisons.map { $0.sigma * $0.sigma }.reduce(0, +) / count
        let expected = VO2Linear.dot(gradient, prior.covariance * gradient) + noise / effective
        return expected > 0 ? averageMiss * averageMiss / expected : nil
    }

    /// Average over the compared blocks of ∂HR/∂X for every solved term.
    private func averageGradient(_ fit: VO2WorkoutFit) -> [Double] {
        let jacobian = fit.jacobian(prior.mean)
        return (0 ..< jacobian.columns).map { column in
            jacobian.column(column).reduce(0, +) / Double(max(jacobian.rows, 1))
        }
    }
}

extension VO2Statistics {
    static func correlation(_ lhs: [Double], _ rhs: [Double]) -> Double {
        guard lhs.count > 1, let meanL = mean(lhs), let meanR = mean(rhs) else { return 0 }
        let covariance = zip(lhs, rhs).reduce(0) { $0 + ($1.0 - meanL) * ($1.1 - meanR) }
        let varianceL = lhs.reduce(0) { $0 + ($1 - meanL) * ($1 - meanL) }
        let varianceR = rhs.reduce(0) { $0 + ($1 - meanR) * ($1 - meanR) }
        guard varianceL > 0, varianceR > 0 else { return 0 }
        return covariance / (varianceL * varianceR).squareRoot()
    }
}
