@testable import Emuqu
import Foundation

/// Per-second heart rate from the TRUE parameters, through the form of
/// section 6 (with World B's departures), computed independently of the
/// engine's own model.
struct VO2SimHeart: Sendable {
    let truth: VO2SimTruth
    /// True effective VO2max for this workout (on the bike, with b).
    let vo2max: Double
    let dayOffset: Double
    let drift: Double
    let heat: Double
    /// How far heart rate is held high during and after a steep descent.
    let descentExtra: Double

    static let noiseSD = 2.5
    static let noiseCorrelationPerStep = 0.92
    static let descentRecoverySeconds = 60.0

    func heartRates(_ motion: VO2SimMotion, random: inout VO2SimRandom) -> [Double] {
        var noise = VO2SimAR1(sd: Self.noiseSD, correlation: VO2SimAR1.perSecond(Self.noiseCorrelationPerStep), random: &random)
        var lag = VO2Units.lagStart
        var movingSeconds = 0.0
        var extra = 0.0
        var result: [Double] = []
        result.reserveCapacity(motion.seconds)
        for second in 0 ..< motion.seconds {
            lag = laggedDemand(lag, demand: motion.demands[second])
            extra = motion.grades[second] < -5 ? descentExtra : extra * exp(-1 / Self.descentRecoverySeconds)
            let effort = (lag - VO2Units.restingCost) / (vo2max - VO2Units.restingCost)
            let rate = line(effort, movingSeconds: movingSeconds) + extra + noise.advance(&random)
            result.append(min(rate, truth.maxHeartRate))
            if motion.isMoving(second) { movingSeconds += 1 }
        }
        return result
    }

    /// One second of the first-order lag; in World B the fall is slower.
    private func laggedDemand(_ lag: Double, demand: Double) -> Double {
        let timeConstant = demand < lag ? truth.lagSeconds * truth.world.fallSlowdown : truth.lagSeconds
        return lag + (1 - exp(-1 / timeConstant)) * (demand - lag)
    }

    private func line(_ effort: Double, movingSeconds: Double) -> Double {
        let resting = truth.trueResting
        let clamped = min(max(effort, 0), 1)
        let shaped = truth.world.reserveExponent == 1 ? effort : pow(max(effort, 0), truth.world.reserveExponent)
        let reserve = shaped + truth.bend * clamped * (1 - clamped)
        let driftTerm = drift * max(0, movingSeconds - VO2HeartRateModel.driftFreeSeconds) / 3600
        let heatTerm = truth.heatResponse * heat * min(2 * effort, 1)
        return resting + (truth.maxHeartRate - resting) * reserve + dayOffset + driftTerm + heatTerm
    }
}

/// Changes made to a workout's true heart rate for the behavior tests.
struct VO2SimHeartRateEdit: Sendable, Equatable {
    /// Added to every reading, or only uphill when `uphillOnly`.
    var bias = 0.0
    var uphillOnly = false
    /// Bursts of false heart rate, as from a strap locking on to cadence.
    var falseBursts = false

    static let none = VO2SimHeartRateEdit()

    func apply(_ rates: inout [Double], motion: VO2SimMotion, random: inout VO2SimRandom) {
        if bias != 0 {
            for second in rates.indices where !uphillOnly || motion.grades[second] > 2 { rates[second] += bias }
        }
        guard falseBursts, rates.count > 900 else { return }
        for _ in 0 ..< 3 {
            let length = random.integer(60 ... 120)
            let start = random.integer(300 ... rates.count - length - 1)
            for second in start ..< start + length { rates[second] = min(rates[second] * 1.45, 205) }
        }
    }
}
