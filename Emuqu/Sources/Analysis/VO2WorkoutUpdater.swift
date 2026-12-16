import Foundation

/// The outcome of one workout (section 9.3), plus the reasons a workout is
/// recorded but not used (sections 2 and 8).
enum VO2WorkoutOutcome: Codable, Equatable, Sendable {
    case used
    case tooLittleEvidence
    case doesNotMatch
    case solverFailure
    case notUsed(VO2NotUsedReason)
    case invalidInput(VO2InputField)
}

enum VO2NotUsedReason: String, Codable, Sendable, Error {
    case trekkingPoles
    case indoor
    case rideWithoutPower
    case missingHeartRate
    case heartRateLimitingMedication
    case noAltitude
    case waitingForMaxHeartRateAnswer
    case restingSourceDisagrees
    case beforeFirstWeight
    case duplicate
    case noTimedTrack
}

/// A value outside the limits of section 2, so the app can say which to check.
enum VO2InputField: String, Codable, Sendable {
    case weight
    case restingHeartRate
    case maxHeartRate
    case age
}

/// Everything one workout's update produced.
struct VO2WorkoutResult: Equatable, Sendable {
    var outcome: VO2WorkoutOutcome
    var steps: [VO2Step]
    var reasons: [VO2BlockReason]
    var comparisons: [VO2Comparison]
    /// Measured minus predicted heart rate at the solution, bpm.
    var residuals: [Double]
    var solution: VO2Solution?
    /// d̄²/E of section 13, when the workout is used.
    var missRatio: Double?
    var lowEffortOnlyCount: Int
    var lowEffortReserveShare: Double?
    var validHeartRateBlocks: Int

    var usefulMinutes: Double { Double(comparisons.count) * Double(VO2Units.stepsPerBlock) * VO2Units.stepSeconds / 60 }

    static func notProcessed(_ outcome: VO2WorkoutOutcome) -> VO2WorkoutResult {
        VO2WorkoutResult(
            outcome: outcome, steps: [], reasons: [], comparisons: [], residuals: [], solution: nil, missRatio: nil,
            lowEffortOnlyCount: 0, lowEffortReserveShare: nil, validHeartRateBlocks: 0
        )
    }
}

/// The persistent state the update reads and replaces: mean and covariance of
/// the thirteen persistent terms.
struct VO2Belief: Codable, Equatable, Sendable {
    var mean: VO2Vector
    var covariance: VO2Matrix
}

/// Sections 8 and 9 for one workout, from the stored belief before it.
struct VO2WorkoutUpdater: Sendable {
    let input: VO2WorkoutInput
    let context: VO2WorkoutContext
    let belief: VO2Belief
    /// Section 8 escape rule: the share of exp(v) used for the effort floor.
    let effortScale: Double

    static let minimumComparisons = 20
    static let worstMissingHeartRate = 0.30
    static let startingCorrelation = 0.78
    static let correlationRefitThreshold = 0.80
    static let largestCorrelation = 0.93
    static let minimumCorrelationPairs = 30

    func update() -> VO2WorkoutResult {
        if let field = VO2InputLimits.invalidField(context) { return .notProcessed(.invalidInput(field)) }
        if let reason = notUsedReason() { return .notProcessed(.notUsed(reason)) }
        let steps = VO2StepBuilder(input: input).build()
        let model = heartRateModel(steps)
        let prior = VO2Prior(input: input, belief: belief)
        let selector = VO2BlockSelector(model: model, profile: input.profile, readings: input.heartRates, highestRefusedReading: context.highestRefusedReading)
        let selection = selector.select(prior: prior.mean, effortVO2max: model.effectiveVO2max(prior.mean) * effortScale)
        var result = VO2WorkoutResult.notProcessed(.tooLittleEvidence)
        result.steps = steps
        result.reasons = selection.reasons
        result.lowEffortOnlyCount = selection.lowEffortOnlyCount
        result.lowEffortReserveShare = selection.lowEffortReserveShare
        result.validHeartRateBlocks = selection.validHeartRateBlocks
        if selection.missingHeartRateShare > Self.worstMissingHeartRate { result.outcome = .notUsed(.missingHeartRate); return result }
        guard selection.comparisons.count >= Self.minimumComparisons else { return result }
        let comparisons = VO2NoiseModel(model: model).withNoise(selection.comparisons, prior: prior.mean)
        return VO2WorkoutSolve(model: model, comparisons: comparisons, prior: prior).run(into: result)
    }

    private func notUsedReason() -> VO2NotUsedReason? {
        if input.usedPoles { return .trekkingPoles }
        if input.isIndoor { return .indoor }
        if input.activity == .ride, input.power.isEmpty { return .rideWithoutPower }
        return nil
    }

    private func heartRateModel(_ steps: [VO2Step]) -> VO2HeartRateModel {
        let isRide = input.activity == .ride
        return VO2HeartRateModel(
            steps: steps,
            demandModel: VO2DemandModel(surface: input.surface, packKg: input.packKg, bodyMassKg: context.bodyMassKg),
            isRide: isRide, restingHeartRate: context.restingHeartRate, maxHeartRate: context.maxHeartRate,
            altitudeFactor: VO2HeartRateModel.altitudeFactor(medianAltitude: input.medianAltitude),
            heat: VO2HeartRateModel.heat(temperatureCelsius: input.temperatureCelsius)
        )
    }
}

/// Section 2: values outside these limits are treated as missing.
enum VO2InputLimits {
    static let weight = 30.0 ... 250.0
    static let restingHeartRate = 30.0 ... 110.0
    static let maxHeartRate = 100.0 ... 230.0
    static let age = 18 ... 100
    static let minimumReserve = 40.0

    static func invalidField(_ context: VO2WorkoutContext) -> VO2InputField? {
        if !weight.contains(context.bodyMassKg) { return .weight }
        if !restingHeartRate.contains(context.restingHeartRate) { return .restingHeartRate }
        if !maxHeartRate.contains(context.maxHeartRate) { return .maxHeartRate }
        if context.maxHeartRate < context.restingHeartRate + minimumReserve { return .maxHeartRate }
        return nil
    }
}

/// X0 and P0 of section 9.2: the persistent belief plus the three per-workout
/// terms with their means and SDs from section 7.3.
struct VO2Prior: Sendable {
    let mean: VO2Vector
    let covariance: VO2Matrix

    init(input: VO2WorkoutInput, belief: VO2Belief) {
        let terms = VO2PerWorkoutTerms(input: input)
        mean = VO2Vector(values: belief.mean.values + [0, terms.driftMean, terms.costOffsetMean])
        var covariance = VO2Matrix(rows: VO2Param.totalCount, columns: VO2Param.totalCount)
        covariance = covariance.replacingSubmatrix(Array(0 ..< VO2Param.persistentCount), with: belief.covariance)
        covariance[VO2Param.dayOffset.rawValue, VO2Param.dayOffset.rawValue] = terms.dayOffsetSD * terms.dayOffsetSD
        covariance[VO2Param.drift.rawValue, VO2Param.drift.rawValue] = terms.driftSD * terms.driftSD
        covariance[VO2Param.workoutCostOffset.rawValue, VO2Param.workoutCostOffset.rawValue] = terms.costOffsetSD * terms.costOffsetSD
        self.covariance = covariance
    }
}

/// Section 7.3: the per-workout terms' starting means and SDs.
struct VO2PerWorkoutTerms: Sendable {
    let dayOffsetSD: Double
    let driftMean = 4.0
    let driftSD = 4.0
    let costOffsetMean: Double
    let costOffsetSD: Double

    init(input: VO2WorkoutInput) {
        let unknownTemperature = input.temperatureCelsius == nil ? 3.0 : 0
        let lowHRV = input.lowOvernightHRV ? 4.5 : 0
        dayOffsetSD = (16 + unknownTemperature * unknownTemperature + lowHRV * lowHRV).squareRoot()
        if input.activity == .ride {
            costOffsetMean = 0
            costOffsetSD = 0.03
            return
        }
        let surface = input.surface
        costOffsetMean = surface == .unknown ? 0.05 : 0
        let surfaceSD = (surface == .unknown || surface == .assumedTrail) ? 0.06 : 0
        costOffsetSD = (pow(input.profile.costOffsetSD, 2) + surfaceSD * surfaceSD).squareRoot()
    }
}
