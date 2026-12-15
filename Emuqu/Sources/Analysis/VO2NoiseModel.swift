import Foundation

/// Section 9.1: the noise of each compared block, calculated once per workout
/// from the state before the workout and then held fixed during the solve.
struct VO2NoiseModel: Sendable {
    let model: VO2HeartRateModel

    static let speedError = 0.03
    static let rideError = 0.03
    static let gradeDelta = 0.05
    static let speedDelta = 0.005

    func withNoise(_ comparisons: [VO2Comparison], prior: VO2Vector) -> [VO2Comparison] {
        let lagErrors = VO2HeartRateModel.lagged(demandErrors(prior), steps: model.steps, timeConstant: exp(prior[.logLag]), start: 0)
        let lags = model.lags(prior)
        let vo2max = model.effectiveVO2max(prior)
        return comparisons.map { comparison in
            var copy = comparison
            let covered = comparison.firstStep ... comparison.lastStep
            let lagError = covered.map { lagErrors[$0] }.reduce(0, +) / Double(covered.count)
            let effort = covered.map { model.effort(lag: lags[$0], vo2max: vo2max) }.reduce(0, +) / Double(covered.count)
            let slope = model.slopeWithRespectToLag(effort: effort, params: prior)
            copy.sigma = (comparison.heartRateNoise * comparison.heartRateNoise + pow(slope * lagError, 2)).squareRoot()
            return copy
        }
    }

    /// σ_D per step. A filled-in step carries the last valid value.
    func demandErrors(_ prior: VO2Vector) -> [Double] {
        var last = 0.0
        return model.steps.map { step in
            if !step.isFilled { last = demandError(step.workload, prior: prior, gradeSD: step.gradeSD) }
            return last
        }
    }

    private func demandError(_ workload: VO2Workload, prior: VO2Vector, gradeSD: Double) -> Double {
        switch workload {
        case let .foot(speed, grade, gait):
            guard speed >= VO2Units.standingSpeed else { return 0 }
            let terms = prior.costTerms(gait: gait)
            let byGrade = footDifference(speed, grade, gait, terms, gradeStep: Self.gradeDelta, speedFactor: 0) / (2 * Self.gradeDelta)
            let bySpeed = footDifference(speed, grade, gait, terms, gradeStep: 0, speedFactor: Self.speedDelta) / (2 * Self.speedDelta)
            return (pow(byGrade * gradeSD, 2) + pow(bySpeed * Self.speedError, 2)).squareRoot()
        case .ride:
            return Self.rideError * model.demandModel.demand(workload, terms: prior.costTerms(gait: nil))
        case .standing, .lagStart:
            return 0
        }
    }

    /// D(upper) − D(lower) for a central difference in grade or relative speed.
    private func footDifference(_ speed: Double, _ grade: Double, _ gait: VO2Gait, _ terms: VO2CostTerms, gradeStep: Double, speedFactor: Double) -> Double {
        let demand = model.demandModel
        let upper = demand.movingFootDemand(speed: speed * (1 + speedFactor), grade: grade + gradeStep, gait: gait, terms: terms)
        let lower = demand.movingFootDemand(speed: speed * (1 - speedFactor), grade: grade - gradeStep, gait: gait, terms: terms)
        return upper - lower
    }
}
