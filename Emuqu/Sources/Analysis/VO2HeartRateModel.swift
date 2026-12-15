import Foundation

/// Section 6: from the oxygen cost of each step to the heart rate it should
/// produce, for one prepared workout and any parameter vector.
struct VO2HeartRateModel: Sendable {
    let steps: [VO2Step]
    let demandModel: VO2DemandModel
    let isRide: Bool
    let restingHeartRate: Double
    let maxHeartRate: Double
    /// Altitude factor A (section 6.2).
    let altitudeFactor: Double
    /// clamp((temperature − 15)/10, 0, 2.5); 0 when temperature is unknown.
    let heat: Double

    static let driftFreeSeconds = 900.0

    static func altitudeFactor(medianAltitude: Double?) -> Double {
        let altitude = medianAltitude ?? 300
        return max(0.6, 1 - 0.063 * max(0, (altitude - 300) / 1000))
    }

    static func heat(temperatureCelsius: Double?) -> Double {
        guard let temperatureCelsius else { return 0 }
        return min(max((temperatureCelsius - 15) / 10, 0), 2.5)
    }

    /// Effective VO2max for this workout: on the bike `b` is added.
    func effectiveVO2max(_ params: VO2Vector) -> Double {
        exp(params[.logVO2max] + (isRide ? params[.bikeOffset] : 0)) * altitudeFactor
    }

    func demands(_ params: VO2Vector) -> [Double] {
        let walk = params.costTerms(gait: .walk)
        let run = params.costTerms(gait: .run)
        return steps.map { step in
            demandModel.demand(step.workload, terms: Self.gait(of: step.workload) == .run ? run : walk)
        }
    }

    static func gait(of workload: VO2Workload) -> VO2Gait? {
        if case let .foot(_, _, gait) = workload { return gait }
        return nil
    }

    /// First-order lag on clock time: a = 1 − exp(−5/τ), restarting at the
    /// lag start after a long gap.
    static func lagged(_ values: [Double], steps: [VO2Step], timeConstant: Double, start: Double) -> [Double] {
        let gain = 1 - exp(-VO2Units.stepSeconds / timeConstant)
        var level = start
        return values.indices.map { index in
            if steps[index].restartsLag { level = start }
            level += gain * (values[index] - level)
            return level
        }
    }

    func lags(_ params: VO2Vector) -> [Double] {
        Self.lagged(demands(params), steps: steps, timeConstant: exp(params[.logLag]), start: VO2Units.lagStart)
    }

    /// Effort r = (L − REST)/(V_eff − REST), with no upper limit.
    func effort(lag: Double, vo2max: Double) -> Double {
        (lag - VO2Units.restingCost) / (vo2max - VO2Units.restingCost)
    }

    /// Predicted heart rate at each step's middle.
    func stepHeartRates(_ params: VO2Vector) -> [Double] {
        let vo2max = effectiveVO2max(params)
        let lagValues = lags(params)
        return steps.indices.map { index in
            heartRate(effort: effort(lag: lagValues[index], vo2max: vo2max), movingSeconds: steps[index].movingSeconds, params: params)
        }
    }

    func heartRate(effort: Double, movingSeconds: Double, params: VO2Vector) -> Double {
        let resting = restingHeartRate + params[.restingOffset]
        let clamped = min(max(effort, 0), 1)
        let line = effort + params[.bend] * clamped * (1 - clamped)
        let drift = params[.drift] * max(0, movingSeconds - Self.driftFreeSeconds) / 3600
        let heatTerm = params[.heatResponse] * heat * min(2 * effort, 1)
        return resting + (maxHeartRate - resting) * line + params[.dayOffset] + drift + heatTerm
    }

    /// ∂HR/∂L at an effort, for the noise model of section 9.1.
    func slopeWithRespectToLag(effort: Double, params: VO2Vector) -> Double {
        let resting = restingHeartRate + params[.restingOffset]
        let reserve = effectiveVO2max(params) - VO2Units.restingCost
        let clamped = min(max(effort, 0), 1)
        let bendSlope = (effort > 0 && effort < 1) ? params[.bend] * (1 - 2 * clamped) : 0
        let heatSlope = 2 * effort < 1 ? params[.heatResponse] * heat * 2 : 0
        return ((maxHeartRate - resting) * (1 + bendSlope) + heatSlope) / reserve
    }
}

/// Predicted heart rate at any time, in a straight line between step middles.
struct VO2HeartRateTrace: Sendable {
    let values: [Double]

    func value(at time: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let position = time / VO2Units.stepSeconds - 0.5
        if position <= 0 { return values[0] }
        let lower = Int(position.rounded(.down))
        if lower >= values.count - 1 { return values[values.count - 1] }
        let share = position - Double(lower)
        return values[lower] + share * (values[lower + 1] - values[lower])
    }

    /// Mean over a span, sampled each second; a point reading is one moment.
    func mean(from start: Double, to end: Double) -> Double {
        guard end > start else { return value(at: start) }
        let samples = max(1, Int((end - start).rounded(.up)))
        let total = (0 ..< samples).reduce(0.0) { $0 + value(at: start + (Double($1) + 0.5) * (end - start) / Double(samples)) }
        return total / Double(samples)
    }
}
