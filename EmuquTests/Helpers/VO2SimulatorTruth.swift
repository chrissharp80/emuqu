@testable import Emuqu
import Foundation

/// The simulated worlds of section 17.2.
enum VO2SimWorld: String, Sendable {
    /// Matches the model's form.
    case a
    /// Deliberately different: hills priced by ACSM's grade term, heart rate
    /// that falls more slowly than it rises, and reserve to the power 0.93.
    case b
    /// True walking cost is the design's blend divided by 1.115.
    case c
    /// True walking cost is the design's blend divided by 0.87.
    case d

    var walkCostDivisor: Double {
        switch self {
        case .c: 1.115
        case .d: 0.87
        case .a, .b: 1
        }
    }

    /// How much longer the heart-rate lag is while heart rate is falling.
    var fallSlowdown: Double { self == .b ? 1.6 : 1 }

    /// Heart-rate reserve follows oxygen reserve to this power.
    var reserveExponent: Double { self == .b ? 0.93 : 1 }
}

/// One simulated person's true parameters. Heart rate is produced from these,
/// never from the engine's own state.
struct VO2SimTruth: Sendable {
    var world: VO2SimWorld
    var age: Int
    var isFemale: Bool
    var weightKg: Double
    var startVO2max: Double
    var walkEconomy: Double
    var walkHill: Double
    var trailCost: Double
    var runEconomy: Double
    var runHill: Double
    var efficiency: Double
    var bikeOffset: Double
    var rampBias: Double
    var bend: Double
    var lagSeconds: Double
    var heatResponse: Double
    var maxHeartRate: Double
    /// The resting heart rate the app reads (Apple Health resting).
    var restingMeasured: Double
    /// True resting heart rate minus the measured one.
    var restingOffset: Double
    /// Where true walking cost sits between LCDA (0) and Minimum Mechanics (1).
    var blendPosition: Double
    var bodyDataError: Double
    /// The share of VO2max an ordinary walk stays under.
    var effortLimit: Double

    var formulaMaximum: Double { Double(MaxHeartRate.tanaka(age: age)) }
    var trueResting: Double { restingMeasured + restingOffset }

    static func draw(world: VO2SimWorld, random: inout VO2SimRandom) -> VO2SimTruth {
        let age = random.integer(25 ... 65)
        let isFemale = random.chance(0.5)
        let weight = isFemale ? random.uniform(55 ... 80) : random.uniform(65 ... 95)
        let vo2max = min(max(random.normal(mean: 42, sd: 8), 25), 62)
        var truth = VO2SimTruth(
            world: world, age: age, isFemale: isFemale, weightKg: weight, startVO2max: vo2max,
            walkEconomy: 0, walkHill: 0, trailCost: log(1.10), runEconomy: 0, runHill: 0, efficiency: 0, bikeOffset: -0.10,
            rampBias: 0, bend: 0, lagSeconds: 57, heatResponse: 2.5, maxHeartRate: 0, restingMeasured: 60, restingOffset: 0,
            blendPosition: VO2SimCost.designBlendPosition, bodyDataError: 0, effortLimit: 0.7
        )
        truth.drawPersonalTerms(&random)
        truth.drawHeart(&random)
        // Drawn in every world, so a world that fixes it keeps the same
        // people as World A; Worlds C and D use the design's own blend.
        let position = random.uniform(0 ... 1)
        truth.blendPosition = world == .c || world == .d ? VO2SimCost.designBlendPosition : position
        truth.bodyDataError = random.normal(mean: 0, sd: 5.7)
        truth.effortLimit = random.uniform(0.65 ... 0.8)
        return truth
    }

    /// Economy, hill, trail and cycling terms, spread as the starting SDs of
    /// section 7.1 and the World A definition say.
    private mutating func drawPersonalTerms(_ random: inout VO2SimRandom) {
        walkEconomy = random.normal(mean: 0, sd: 0.08)
        walkHill = random.normal(mean: 0, sd: 0.10)
        trailCost = log(1.10) + random.normal(mean: 0, sd: 0.06)
        runEconomy = random.normal(mean: 0, sd: 0.08)
        runHill = random.normal(mean: 0, sd: 0.10)
        efficiency = random.normal(mean: 0, sd: 0.06)
        bikeOffset = random.normal(mean: -0.10, sd: 0.07)
        rampBias = random.normal(mean: 0, sd: 0.128)
        bend = random.normal(mean: 0, sd: 0.10)
    }

    private mutating func drawHeart(_ random: inout VO2SimRandom) {
        lagSeconds = min(max(57 * exp(random.normal(mean: 0, sd: 0.3)), 20), 170)
        heatResponse = min(max(random.normal(mean: 2.5, sd: 1), 0), 8)
        restingMeasured = random.uniform(50 ... 70)
        restingOffset = random.normal(mean: 0, sd: 3)
        maxHeartRate = max(formulaMaximum + random.normal(mean: 0, sd: 9), restingMeasured + 50)
    }
}

/// The true oxygen cost of moving in each world, mL/kg/min.
enum VO2SimCost {
    /// The design's own walking blend, halfway between LCDA and Minimum
    /// Mechanics in log terms.
    static let designBlendPosition = 0.5

    static func walkGross(_ truth: VO2SimTruth, speed: Double, grade: Double) -> Double {
        switch truth.world {
        case .a: blended(speed, grade, position: truth.blendPosition)
        case .b: acsmClimb(speed, grade, position: truth.blendPosition)
        case .c, .d: VO2CostModel.walk(speed: speed, grade: grade) / truth.world.walkCostDivisor
        }
    }

    /// LCDA moved toward Minimum Mechanics by `position` in log terms, with
    /// the ratio frozen at its zero-grade value on descents, as in the design's
    /// own blend; position 0.5 is that blend.
    static func blended(_ speed: Double, _ grade: Double, position: Double) -> Double {
        let uphill = max(grade, 0)
        let ratio = VO2CostModel.minimumMechanics(speed: speed, grade: uphill) / VO2CostModel.lcda(speed: speed, grade: uphill)
        return VO2CostModel.lcda(speed: speed, grade: grade) * pow(ratio, position)
    }

    /// Level cost from the person's point between the two validated models,
    /// as in World A, with ACSM's grade term, 1.08·S·G, for climbs. ACSM's
    /// own level term is not used: it reads 2.11 mL/kg/min below measured
    /// cost in 235 adults (Moore et al. 2021) and below nearly all of 127
    /// published group means (Ludlow and Weyand 2016). Its grade term held
    /// to 27 percent grade at 0.83 m/s (Dalleck et al. 2005). Descents keep
    /// LCDA's shape on the level cost.
    static func acsmClimb(_ speed: Double, _ grade: Double, position: Double) -> Double {
        let level = blended(speed, 0, position: position)
        guard grade < 0 else { return level + 1.08 * speed * grade }
        return level * VO2CostModel.lcda(speed: speed, grade: grade) / VO2CostModel.lcda(speed: speed, grade: 0)
    }

    /// Section 5.3's form with the true terms. Speed is along the slope.
    static func footDemand(_ truth: VO2SimTruth, gait: VO2Gait, speed: Double, grade: Double, onTrail: Bool, economyShift: Double) -> Double {
        guard speed >= VO2Units.standingSpeed else { return VO2Units.standingCost }
        let level = gross(truth, gait: gait, speed: speed, grade: 0)
        var climb = gross(truth, gait: gait, speed: speed, grade: grade) - level
        if grade > 0 { climb *= exp(gait == .run ? truth.runHill : truth.walkHill) }
        let surface = onTrail ? exp(truth.trailCost) : 1
        let economy = (gait == .run ? truth.runEconomy : truth.walkEconomy) + economyShift
        return VO2Units.restingCost + (level - VO2Units.restingCost + climb) * surface * exp(economy)
    }

    static func gross(_ truth: VO2SimTruth, gait: VO2Gait, speed: Double, grade: Double) -> Double {
        gait == .run ? VO2CostModel.run(speed: speed, grade: grade) : walkGross(truth, speed: speed, grade: grade)
    }

    /// Section 5.4's form with the true cycling efficiency.
    static func rideDemand(_ truth: VO2SimTruth, power: Double) -> Double {
        7 + 10.8 * power / truth.weightKg * exp(truth.efficiency)
    }
}
