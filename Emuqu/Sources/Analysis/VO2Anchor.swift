import Foundation

/// A lab VO2max or a bike ramp test, entered with its date (section 9.5).
struct VO2Anchor: Codable, Equatable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case labTreadmill(vo2max: Double)
        case labBike(vo2max: Double)
        case rampTest(watts: Double)
    }

    var id: String
    var date: Date
    var kind: Kind
    /// Altitude above sea level where the test was done, when known.
    var altitudeMeters: Double?

    var altitudeFactor: Double { VO2HeartRateModel.altitudeFactor(medianAltitude: altitudeMeters) }
    var isLabTest: Bool { if case .rampTest = kind { return false } else { return true } }
}

/// Why an anchor was not applied.
enum VO2AnchorRejection: String, Codable, Error, Sendable {
    case valueOutOfRange
    case pushesStateOutOfRange
    case alreadyApplied
}

/// Section 9.5: each anchor is one linear observation applied with the
/// Joseph-form Kalman update, all of it on a copy of the state that is kept
/// only when every check passes.
enum VO2AnchorUpdate {
    static let rampPower = 50.0 ... 600.0
    static let anchorVO2max = 15.0 ... 90.0
    static let labSD = 2.0
    static let rampRepeatSD = 0.013
    static let rampFormulaSD = 0.129

    /// FRIEND, men and women: VO2max = 1.74·(6.12·W ÷ m) + 3.5.
    static func friend(watts: Double, massKg: Double) -> Double {
        1.74 * (6.12 * watts / massKg) + 3.5
    }

    static func apply(_ anchor: VO2Anchor, to state: VO2State) -> Result<VO2State, VO2AnchorRejection> {
        if state.anchors.appliedIDs.contains(anchor.id) { return .failure(.alreadyApplied) }
        guard let observation = observation(anchor, massKg: state.weightInUse) else { return .failure(.valueOutOfRange) }
        var prepared = state
        if case .rampTest = anchor.kind, !state.anchors.hasRampTest { prepared.belief = preparingFirstRamp(state.belief) }
        let updated = josephUpdate(prepared.belief, row: observation.row, value: observation.value, variance: observation.variance)
        guard updated.mean.isInsideRanges else { return .failure(.pushesStateOutOfRange) }
        var result = prepared.replacingBelief(with: updated)
        result.anchors.appliedIDs.insert(anchor.id)
        if anchor.isLabTest { result.anchors.latestLabTest = max(anchor.date, state.anchors.latestLabTest ?? anchor.date) }
        if !anchor.isLabTest { result.anchors.latestRampTest = max(anchor.date, state.anchors.latestRampTest ?? anchor.date) }
        return .success(result)
    }

    struct Observation {
        var row: [Double]
        var value: Double
        var variance: Double
    }

    static func observation(_ anchor: VO2Anchor, massKg: Double) -> Observation? {
        switch anchor.kind {
        case let .labTreadmill(vo2max):
            guard anchorVO2max.contains(vo2max) else { return nil }
            return Observation(row: row([.logVO2max]), value: log(vo2max / anchor.altitudeFactor), variance: pow(labSD / vo2max, 2))
        case let .labBike(vo2max):
            guard anchorVO2max.contains(vo2max) else { return nil }
            return Observation(row: row([.logVO2max, .bikeOffset]), value: log(vo2max / anchor.altitudeFactor), variance: pow(labSD / vo2max, 2))
        case let .rampTest(watts):
            let vo2max = friend(watts: watts, massKg: massKg)
            guard rampPower.contains(watts), anchorVO2max.contains(vo2max) else { return nil }
            return Observation(row: row([.logVO2max, .bikeOffset, .rampBias]), value: log(vo2max / anchor.altitudeFactor), variance: rampRepeatSD * rampRepeatSD)
        }
    }

    static func row(_ params: [VO2Param]) -> [Double] {
        var row = Array(repeating: 0.0, count: VO2Param.persistentCount)
        for param in params { row[param.rawValue] = 1 }
        return row
    }

    /// Just before the first ramp test: Var(ρ) = 0.129² − 0.013², with the
    /// covariances of ρ left at 0, so one test counts as an error of 12.9 percent.
    static func preparingFirstRamp(_ belief: VO2Belief) -> VO2Belief {
        var copy = belief
        let index = VO2Param.rampBias.rawValue
        for other in 0 ..< VO2Param.persistentCount {
            copy.covariance[index, other] = 0
            copy.covariance[other, index] = 0
        }
        copy.covariance[index, index] = rampFormulaSD * rampFormulaSD - rampRepeatSD * rampRepeatSD
        return copy
    }

    /// x1 = x + K(z − hᵀx), P1 = (I − K·hᵀ)·P·(I − K·hᵀ)ᵀ + K·r·Kᵀ.
    static func josephUpdate(_ belief: VO2Belief, row: [Double], value: Double, variance: Double) -> VO2Belief {
        let projected = belief.covariance * row
        let innovationVariance = VO2Linear.dot(row, projected) + variance
        let gain = projected.map { $0 / innovationVariance }
        let innovation = value - VO2Linear.dot(row, belief.mean.values)
        let mean = VO2Vector(values: VO2Linear.add(belief.mean.values, gain.map { $0 * innovation }))
        let size = row.count
        var reduction = VO2Matrix.identity(size)
        var noise = VO2Matrix(rows: size, columns: size)
        for rowIndex in 0 ..< size {
            for column in 0 ..< size {
                reduction[rowIndex, column] -= gain[rowIndex] * row[column]
                noise[rowIndex, column] = gain[rowIndex] * variance * gain[column]
            }
        }
        let covariance = reduction * belief.covariance * reduction.transposed + noise
        return VO2Belief(mean: mean, covariance: covariance.symmetrized)
    }
}
