import Foundation

/// One linearization of the section 9.2 objective at a point: weights
/// ω = 5/(4 + e′²), H = P0⁻¹ + Jᵀ·diag(ω)·J and the descent direction.
struct VO2NormalSystem: Sendable {
    let fit: VO2WorkoutFit
    let params: VO2Vector
    let residuals: [Double]
    let jacobian: VO2Matrix
    let objective: Double
    /// Jᵀ·diag(ω)·e′ − P0⁻¹·(X − X0).
    let descent: [Double]
    let hessian: VO2Matrix
    /// Parameters not held at a limit by the active set.
    let free: [Int]

    struct Step {
        var params: VO2Vector
        var change: [Double]
        var predictedImprovement: Double
    }

    init(fit: VO2WorkoutFit, params: VO2Vector) {
        self.fit = fit
        self.params = params
        residuals = fit.residuals(params)
        jacobian = fit.jacobian(params)
        objective = fit.objective(params, residuals: residuals)
        let weights = residuals.map { 5 / (4 + $0 * $0) }
        hessian = fit.priorPrecision + Self.weightedGram(jacobian, weights: weights)
        let offset = VO2Linear.subtract(params.values, fit.priorMean.values)
        descent = VO2Linear.subtract(jacobian.transposed * zip(weights, residuals).map(*), fit.priorPrecision * offset)
        free = Self.freeParameters(params, descent: descent)
    }

    /// Jᵀ·diag(w)·J.
    static func weightedGram(_ jacobian: VO2Matrix, weights: [Double]) -> VO2Matrix {
        var weighted = jacobian
        for row in 0 ..< jacobian.rows {
            for column in 0 ..< jacobian.columns { weighted[row, column] *= weights[row] }
        }
        return jacobian.transposed * weighted
    }

    /// A parameter at a limit that the descent direction would push further
    /// out is held fixed; one that can move back inside is free again.
    static func freeParameters(_ params: VO2Vector, descent: [Double]) -> [Int] {
        params.values.indices.filter { index in
            let param = VO2Param.allCases[index]
            let value = params.values[index]
            let pushedDown = value <= param.range.lowerBound && descent[index] < 0
            let pushedUp = value >= param.range.upperBound && descent[index] > 0
            return !pushedDown && !pushedUp
        }
    }

    /// The step for the free parameters with damping·diag(H) added, clipped
    /// to the limits.
    func step(damping: Double) -> Step? {
        var system = hessian.submatrix(free)
        for index in free.indices { system[index, index] *= 1 + damping }
        guard let solved = VO2Linear.solve(system, free.map { descent[$0] }) else { return nil }
        var moved = params
        for (position, index) in free.enumerated() { moved.values[index] += solved[position] }
        moved = moved.clamped()
        let change = VO2Linear.subtract(moved.values, params.values)
        let improvement = VO2Linear.dot(descent, change) - VO2Linear.dot(change, hessian * change) / 2
        return Step(params: moved, change: change, predictedImprovement: improvement)
    }

    /// H at this point with every weight capped at 1, over all parameters.
    func information(capWeights: Bool) -> VO2Matrix {
        let weights = residuals.map { capWeights ? min(1, 5 / (4 + $0 * $0)) : 5 / (4 + $0 * $0) }
        return (fit.priorPrecision + Self.weightedGram(jacobian, weights: weights)).symmetrized
    }
}
