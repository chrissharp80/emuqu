@testable import Emuqu
import Foundation

extension VO2SimScenario {
    /// A World A scenario under a name and seed, changed as given.
    static func named(_ name: String, seed: UInt64, _ change: (inout VO2SimScenario) -> Void = { _ in }) -> VO2SimScenario {
        var scenario = VO2SimScenario(name: name, seed: seed)
        change(&scenario)
        return scenario
    }
}

/// The populations of section 17.2. Seeds are fixed so every limit is a
/// regression check; a variant keeps its base's seed so it simulates the same
/// people and walks with one thing changed.
enum VO2SimScenarios {
    static let worldA = VO2SimScenario.named("A-age-formula", seed: 0xA_0001)
    static let worldAKnownMax = worldA.variant("known-max") { $0.maxHeartRate = .known(within: 4) }
    static let worldARamp = worldA.variant("ramp") { $0.anchor = .rampTest(day: 1) }
    static let worldALab = worldA.variant("lab") { $0.anchor = .labTest(day: $0.lastDay - 90) }
    static let worldB = VO2SimScenario.named("B-age-formula", seed: 0xB_0001) { $0.world = .b }
    static let worldBKnownMax = worldB.variant("known-max") { $0.maxHeartRate = .known(within: 4) }
    /// Section 17.2 defines Worlds C and D as World A with only the true
    /// walking cost changed, so they are World A's people and walks.
    static let worldC = worldA.variant("C") { $0.name = "C"; $0.world = .c }
    static let worldD = worldA.variant("D") { $0.name = "D"; $0.world = .d }

    static let maxAboveFormula = worldA.variant("max-plus-20") { $0.maxHeartRate = .formulaOffset(20) }
    static let maxBelowFormula = worldA.variant("max-minus-20") { $0.maxHeartRate = .formulaOffset(-20) }
    static let gradeHigh = worldA.variant("grade-high") { $0.sensors.gradeScale = 1.1 }
    static let gradeLow = worldA.variant("grade-low") { $0.sensors.gradeScale = 0.9 }
    static let wrongStart = VO2SimScenario.named("wrong-start", seed: 0x57A_0001) { scenario in
        scenario.fixedVO2max = 45
        scenario.startingEstimate = 25
        scenario.workouts = 20
        scenario.hillyShare = 1
        scenario.hardShare = 1
    }

    /// Every main-world population, for the solver-failure count.
    static let mainWorlds = [worldA, worldAKnownMax, worldARamp, worldALab, worldB, worldBKnownMax, worldC, worldD]

    /// The fast subset in the default suite: the same code paths, two people,
    /// six walks, all hilly so that some of them qualify.
    static let smoke = VO2SimScenario.named("smoke", seed: 0x5_0001) { scenario in
        scenario.people = 2
        scenario.workouts = 6
        scenario.minutes = 35 ... 45
        scenario.hillyShare = 1
        scenario.hardShare = 0.5
    }
}
