@testable import Emuqu
import Foundation

/// SplitMix64: a small seeded generator, so every simulated person, route and
/// noise trace is the same on every run and every machine. The system
/// generator is never used here, because a simulation that changes from run
/// to run cannot hold a regression limit.
struct VO2SimRandom: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// Uniform in [0, 1).
    mutating func uniform() -> Double {
        Double(next() >> 11) * 0x1p-53
    }

    mutating func uniform(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * uniform()
    }

    mutating func integer(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func chance(_ probability: Double) -> Bool {
        uniform() < probability
    }

    /// Standard normal, by Box-Muller.
    mutating func normal() -> Double {
        let first = max(uniform(), 1e-300)
        let second = uniform()
        return (-2 * log(first)).squareRoot() * cos(2 * Double.pi * second)
    }

    mutating func normal(mean: Double, sd: Double) -> Double {
        mean + sd * normal()
    }

    /// A seed for a child stream, so that adding draws to one part of the
    /// simulation never shifts the draws of another.
    static func childSeed(_ seed: UInt64, _ salt: UInt64) -> UInt64 {
        var mixer = VO2SimRandom(seed: seed ^ (salt &* 0xD1B5_4A32_D192_ED03))
        return mixer.next()
    }
}

/// First-order autoregressive noise with a stationary SD and a correlation
/// from one draw to the next.
struct VO2SimAR1: Sendable {
    let sd: Double
    let correlation: Double
    private(set) var value: Double

    init(sd: Double, correlation: Double, random: inout VO2SimRandom) {
        self.sd = sd
        self.correlation = correlation
        value = random.normal(mean: 0, sd: sd)
    }

    /// The correlation per second for a correlation given per 5 s step.
    static func perSecond(_ perStep: Double) -> Double {
        pow(perStep, 1 / VO2Units.stepSeconds)
    }

    mutating func advance(_ random: inout VO2SimRandom) -> Double {
        let innovation = sd * (1 - correlation * correlation).squareRoot()
        value = correlation * value + innovation * random.normal()
        return value
    }
}
