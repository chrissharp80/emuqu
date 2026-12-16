import Foundation

/// The solved terms of the VO2max estimate, in the order of the state vector.
/// The first thirteen persist between workouts (section 7.1); the last three
/// are solved fresh for each workout and then discarded (section 7.3).
enum VO2Param: Int, CaseIterable, Codable, Sendable {
    case logVO2max
    case walkEconomy
    case walkHill
    case trailCost
    case runEconomy
    case runHill
    case cyclingEfficiency
    case bikeOffset
    case logLag
    case bend
    case heatResponse
    case restingOffset
    case rampBias
    case dayOffset
    case drift
    case workoutCostOffset

    static let persistentCount = 13
    static let totalCount = 16
    static let persistent: [VO2Param] = allCases.filter(\.isPersistent)

    var isPersistent: Bool { rawValue < Self.persistentCount }

    /// Allowed range (sections 7.1 and 7.3).
    var range: ClosedRange<Double> {
        switch self {
        case .logVO2max: log(12.0) ... log(95.0)
        case .walkEconomy, .runEconomy: -0.5 ... 0.5
        case .walkHill, .runHill: -0.8 ... 0.8
        case .trailCost: -0.2 ... 0.5
        case .cyclingEfficiency, .workoutCostOffset: -0.3 ... 0.3
        case .bikeOffset: -0.5 ... 0.3
        case .logLag: log(15.0) ... log(180.0)
        case .bend: -0.6 ... 0.6
        case .heatResponse: 0 ... 8
        case .restingOffset: -15 ... 15
        case .rampBias: -0.5 ... 0.5
        case .dayOffset: -30 ... 30
        case .drift: -20 ... 40
        }
    }

    /// Finite-difference step (section 9.2).
    var differenceStep: Double {
        switch self {
        case .logVO2max, .walkEconomy, .runEconomy, .cyclingEfficiency, .bikeOffset, .rampBias, .workoutCostOffset: 0.01
        case .walkHill, .runHill, .trailCost, .bend: 0.02
        case .logLag: 0.05
        case .heatResponse: 0.2
        case .restingOffset, .dayOffset, .drift: 0.5
        }
    }

    func clamp(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// A parameter vector indexed by `VO2Param`.
struct VO2Vector: Codable, Equatable, Sendable {
    var values: [Double]

    init(values: [Double]) {
        self.values = values
    }

    init(count: Int) {
        values = Array(repeating: 0, count: count)
    }

    subscript(_ param: VO2Param) -> Double {
        get { values[param.rawValue] }
        set { values[param.rawValue] = newValue }
    }

    var count: Int { values.count }

    /// Every entry held inside its allowed range.
    func clamped() -> VO2Vector {
        var copy = self
        for index in values.indices {
            copy.values[index] = VO2Param.allCases[index].clamp(values[index])
        }
        return copy
    }

    /// True when every entry lies inside its allowed range.
    var isInsideRanges: Bool {
        values.indices.allSatisfy { VO2Param.allCases[$0].range.contains(values[$0]) }
    }

    /// Cost terms for one gait (walking and running have their own economy
    /// and hill factor) or for riding.
    func costTerms(gait: VO2Gait?) -> VO2CostTerms {
        let isRun = gait == .run
        return VO2CostTerms(
            economy: self[isRun ? .runEconomy : .walkEconomy],
            hill: self[isRun ? .runHill : .walkHill],
            trail: self[.trailCost],
            efficiency: self[.cyclingEfficiency],
            workoutOffset: values.count > VO2Param.workoutCostOffset.rawValue ? self[.workoutCostOffset] : 0
        )
    }
}
