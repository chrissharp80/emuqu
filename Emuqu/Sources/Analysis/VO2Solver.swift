import Foundation

/// The result of section 9.2 for one workout.
struct VO2Solution: Equatable, Sendable {
    var params: VO2Vector
    var covariance: VO2Matrix
    var converged: Bool
    var isCovariancePositiveDefinite: Bool
    var paramsAtLimit: [VO2Param]
}

/// Section 9.2: Levenberg-Marquardt with a Student-t loss, an active set for
/// the parameter limits, and three starting points.
struct VO2Solver: Sendable {
    let fit: VO2WorkoutFit

    static let maximumIterations = 25
    static let maximumDampingTries = 8
    static let startingDamping = 0.001
    static let dampingFactor = 5.0
    static let startOffset = 0.3
    static let changeTolerance = 0.05
    static let improvementTolerance = 0.01

    func solve() -> VO2Solution {
        var state = VO2SolverState(params: startingPoint(), damping: Self.startingDamping)
        for _ in 0 ..< Self.maximumIterations {
            switch iterate(&state) {
            case .converged: return finish(state.params, converged: true)
            case .failed: return finish(state.params, converged: false)
            case .continuing: continue
            }
        }
        return finish(state.params, converged: false)
    }

    /// Whichever of X0, X0 with v + 0.3 and X0 with v − 0.3 has the lowest F.
    func startingPoint() -> VO2Vector {
        let candidates = [0, Self.startOffset, -Self.startOffset].map { offset -> VO2Vector in
            var start = fit.priorMean
            start[.logVO2max] += offset
            return start.clamped()
        }
        return candidates.min { fit.objective($0) < fit.objective($1) } ?? fit.priorMean
    }

    private func iterate(_ state: inout VO2SolverState) -> VO2IterationOutcome {
        let system = VO2NormalSystem(fit: fit, params: state.params)
        guard let undamped = system.step(damping: 0) else { return .failed }
        let isSmall = isSmallChange(undamped.change, free: system.free)
        let isFlat = undamped.predictedImprovement < Self.improvementTolerance
        if isSmall, isFlat { return .converged }
        if isSmall { state.damping /= Self.dampingFactor }
        if takeDampedStep(&state, system: system) { return .continuing }
        return isFlat ? .converged : .failed
    }

    /// Up to eight tries, raising the damping fivefold each time F rises.
    private func takeDampedStep(_ state: inout VO2SolverState, system: VO2NormalSystem) -> Bool {
        let current = system.objective
        for _ in 0 ..< Self.maximumDampingTries {
            guard let step = system.step(damping: state.damping) else { return false }
            let candidate = step.params
            if fit.objective(candidate) < current {
                state.params = candidate
                state.damping /= Self.dampingFactor
                return true
            }
            state.damping *= Self.dampingFactor
        }
        return false
    }

    private func isSmallChange(_ change: [Double], free: [Int]) -> Bool {
        free.allSatisfy { abs(change[$0]) < Self.changeTolerance * VO2Param.allCases[$0].differenceStep }
    }

    /// The covariance at the solution, with weights capped at 1 and the
    /// limits ignored, which leaves the range wider rather than narrower.
    private func finish(_ params: VO2Vector, converged: Bool) -> VO2Solution {
        let system = VO2NormalSystem(fit: fit, params: params)
        let information = system.information(capWeights: true)
        let covariance = VO2Linear.inverse(information)
        let atLimit = VO2Param.allCases.filter { $0.rawValue < params.count && Self.isAtLimit(params[$0], $0) }
        return VO2Solution(
            params: params, covariance: covariance ?? information, converged: converged,
            isCovariancePositiveDefinite: covariance.map(VO2Linear.isPositiveDefinite) ?? false, paramsAtLimit: atLimit
        )
    }

    static func isAtLimit(_ value: Double, _ param: VO2Param) -> Bool {
        let tolerance = param.differenceStep * 1e-6
        return value <= param.range.lowerBound + tolerance || value >= param.range.upperBound - tolerance
    }
}

/// The moving parts of one solve.
struct VO2SolverState: Sendable {
    var params: VO2Vector
    var damping: Double
}

enum VO2IterationOutcome {
    case continuing
    case converged
    case failed
}
