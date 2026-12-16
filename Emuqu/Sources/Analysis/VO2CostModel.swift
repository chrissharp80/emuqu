import Foundation

/// Fixed quantities of the VO2max estimate: units, the internal time grid and
/// the oxygen cost of rest and of standing.
enum VO2Units {
    /// Converts W/kg to mL O2/kg/min at 20.1 J per mL of oxygen.
    static let wattsPerKgToOxygen = 60.0 / 20.1
    /// Resting oxygen uptake, mL/kg/min; the anchor of the oxygen reserve.
    static let restingCost = 3.5
    /// Oxygen cost of standing still, mL/kg/min.
    static let standingCost = 4.3
    /// Where the heart-rate lag starts and restarts, mL/kg/min.
    static let lagStart = 4.5
    /// Length of one internal step, seconds.
    static let stepSeconds = 5.0
    /// Steps in one comparison block (15 s).
    static let stepsPerBlock = 3
    /// Below this along-slope speed a step counts as standing, m/s.
    static let standingSpeed = 0.3
}

/// The published oxygen-cost equations: LCDA (Looney et al. 2019), Minimum
/// Mechanics (Weyand et al. 2021), their blend for walking, RE3 running
/// (Looney, Hoogkamer, Kram 2025 and its 2026 correction) and the ACSM form for
/// cycling. Speed in m/s along the slope, grade in percent, results in mL/kg/min.
enum VO2CostModel {
    static func lcda(speed: Double, grade: Double) -> Double {
        let level = 1.44 + 1.94 * pow(speed, 0.43) + 0.24 * pow(speed, 4)
        let graded = 0.34 * speed * grade * (1 - pow(1.05, 1 - pow(1.1, grade + 32)))
        return VO2Units.wattsPerKgToOxygen * (level + graded)
    }

    /// Minimum Mechanics, uphill and level form (grade at or above zero).
    static func minimumMechanics(speed: Double, grade: Double) -> Double {
        3.05 + 0.32 * grade + 3.28 + (1 + 0.19 * grade) * 2.66 * speed * speed
    }

    /// Geometric mean of LCDA and Minimum Mechanics, with their ratio frozen
    /// at its zero-grade value on descents.
    static func walk(speed: Double, grade: Double) -> Double {
        let uphill = max(grade, 0)
        let ratio = minimumMechanics(speed: speed, grade: uphill) / lcda(speed: speed, grade: uphill)
        return lcda(speed: speed, grade: grade) * ratio.squareRoot()
    }

    static func run(speed: Double, grade: Double) -> Double {
        let fraction = grade / 100
        let level = 4.43 + 1.51 * speed + 0.37 * speed * speed
        let graded = 30.43 * speed * fraction * (1 - pow(1.133, 1 - pow(1.056, grade + 43)))
        return VO2Units.wattsPerKgToOxygen * (level + graded)
    }

    /// The equation for a gait.
    static func cost(_ gait: VO2Gait, speed: Double, grade: Double) -> Double {
        switch gait {
        case .walk: walk(speed: speed, grade: grade)
        case .run: run(speed: speed, grade: grade)
        }
    }

    /// Along-slope speed from horizontal speed and grade.
    static func alongSlope(horizontalSpeed: Double, grade: Double) -> Double {
        horizontalSpeed * (1 + (grade / 100) * (grade / 100)).squareRoot()
    }
}

/// Walking or running, decided per step from cadence and speed.
enum VO2Gait: String, Codable, Sendable {
    case walk
    case run
}

/// The personal and per-workout terms the cost of a step depends on.
struct VO2CostTerms: Equatable, Sendable {
    var economy: Double
    var hill: Double
    var trail: Double
    var efficiency: Double
    var workoutOffset: Double
}

/// What a step's demand is computed from, once its sensor data are prepared.
enum VO2Workload: Codable, Equatable, Sendable {
    /// Moving on foot: along-slope speed, grade in percent, gait.
    case foot(speed: Double, grade: Double, gait: VO2Gait)
    /// Riding with measured power, watts.
    case ride(power: Double)
    /// Standing still or paused.
    case standing
    /// No workload known yet: the lag is held at its starting value.
    case lagStart
}

/// The surface a foot workout was on, and how it was decided.
enum VO2Surface: String, Codable, Sendable {
    case road
    case grass
    case trail
    case unknown
    case assumedTrail

    /// Tagged trail and assumed trail both use the learned trail cost.
    var usesTrailCost: Bool { self == .trail || self == .assumedTrail }
}

/// Section 5.3 and 5.4: the oxygen demand of one step for given terms.
struct VO2DemandModel: Sendable {
    let surface: VO2Surface
    let packKg: Double
    let bodyMassKg: Double

    func demand(_ workload: VO2Workload, terms: VO2CostTerms) -> Double {
        switch workload {
        case let .foot(speed, grade, gait):
            footDemand(speed: speed, grade: grade, gait: gait, terms: terms)
        case let .ride(power):
            7 + 10.8 * power / bodyMassKg * exp(terms.efficiency + terms.workoutOffset)
        case .standing:
            VO2Units.standingCost
        case .lagStart:
            VO2Units.lagStart
        }
    }

    private func footDemand(speed: Double, grade: Double, gait: VO2Gait, terms: VO2CostTerms) -> Double {
        speed < VO2Units.standingSpeed ? VO2Units.standingCost : movingFootDemand(speed: speed, grade: grade, gait: gait, terms: terms)
    }

    /// The moving formula without the standing cutoff, so a derivative taken
    /// at a speed near 0.3 m/s stays the moving one (section 19).
    func movingFootDemand(speed: Double, grade: Double, gait: VO2Gait, terms: VO2CostTerms) -> Double {
        let level = VO2CostModel.cost(gait, speed: speed, grade: 0)
        var climb = VO2CostModel.cost(gait, speed: speed, grade: grade) - level
        if grade > 0 { climb *= exp(terms.hill) }
        let flat = level - VO2Units.restingCost
        let load = 1 + packKg / bodyMassKg
        return VO2Units.restingCost + (flat + climb) * surfaceFactor(terms) * exp(terms.economy + terms.workoutOffset) * load
    }

    private func surfaceFactor(_ terms: VO2CostTerms) -> Double {
        switch surface {
        case .road, .unknown: 1
        case .grass: 1.08
        case .trail, .assumedTrail: exp(terms.trail)
        }
    }
}
