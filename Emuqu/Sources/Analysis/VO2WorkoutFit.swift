import Foundation

/// The objective of section 9.2 for one workout: standardized, decorrelated
/// residuals of the compared blocks plus the prior.
struct VO2WorkoutFit: Sendable {
    let model: VO2HeartRateModel
    let comparisons: [VO2Comparison]
    let priorMean: VO2Vector
    let priorPrecision: VO2Matrix
    let correlation: Double

    static let correlationHorizon = 40

    /// Predicted block heart rate: the mean prediction over its readings.
    func predictions(_ params: VO2Vector) -> [Double] {
        let trace = VO2HeartRateTrace(values: model.stepHeartRates(params))
        return comparisons.map { comparison in
            let total = comparison.readings.reduce(0.0) { $0 + trace.mean(from: $1.start, to: $1.end) }
            return total / Double(comparison.readings.count)
        }
    }

    /// eᵢ = (measured − predicted)/σᵢ, before decorrelation.
    func standardizedResiduals(_ params: VO2Vector) -> [Double] {
        zip(comparisons, predictions(params)).map { ($0.measured - $1) / $0.sigma }
    }

    /// e′ᵢ = (eᵢ − p·eᵢ₋₁)/√(1 − p²), p = φ^j for a block j after the last compared one.
    func decorrelated(_ values: [Double]) -> [Double] {
        values.indices.map { index in
            guard index > 0 else { return values[0] }
            let weight = carryOver(index)
            return (values[index] - weight * values[index - 1]) / (1 - weight * weight).squareRoot()
        }
    }

    func carryOver(_ index: Int) -> Double {
        let gap = comparisons[index].block - comparisons[index - 1].block
        return gap >= Self.correlationHorizon ? 0 : pow(correlation, Double(gap))
    }

    func residuals(_ params: VO2Vector) -> [Double] {
        decorrelated(standardizedResiduals(params))
    }

    /// F(X) = Σ 2.5·ln(1 + e′²/4) + ½ (X − X0)ᵀ P0⁻¹ (X − X0).
    func objective(_ params: VO2Vector) -> Double {
        objective(params, residuals: residuals(params))
    }

    func objective(_ params: VO2Vector, residuals: [Double]) -> Double {
        let data = residuals.reduce(0) { $0 + 2.5 * log(1 + $1 * $1 / 4) }
        return data + priorPenalty(params)
    }

    func priorPenalty(_ params: VO2Vector) -> Double {
        let offset = VO2Linear.subtract(params.values, priorMean.values)
        return VO2Linear.dot(offset, priorPrecision * offset) / 2
    }

    /// Jacobian of the decorrelated residuals' predictions: column p holds
    /// ∂(predicted/σ)/∂X_p, decorrelated the same way. One-sided at a limit,
    /// taken on the inner side.
    func jacobian(_ params: VO2Vector) -> VO2Matrix {
        var matrix = VO2Matrix(rows: comparisons.count, columns: params.count)
        for param in VO2Param.allCases where param.rawValue < params.count {
            let column = decorrelated(derivative(param, at: params))
            for row in column.indices { matrix[row, param.rawValue] = column[row] }
        }
        return matrix
    }

    private func derivative(_ param: VO2Param, at params: VO2Vector) -> [Double] {
        let step = param.differenceStep
        let value = params[param]
        let upper = min(value + step, param.range.upperBound)
        let lower = max(value - step, param.range.lowerBound)
        guard upper > lower else { return Array(repeating: 0, count: comparisons.count) }
        var high = params
        high[param] = upper
        var low = params
        low[param] = lower
        return zip(scaledPredictions(high), scaledPredictions(low)).map { ($0 - $1) / (upper - lower) }
    }

    private func scaledPredictions(_ params: VO2Vector) -> [Double] {
        zip(predictions(params), comparisons).map { $0 / $1.sigma }
    }
}
