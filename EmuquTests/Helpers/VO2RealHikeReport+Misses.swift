@testable import Emuqu
import Foundation

extension VO2RealHikeReport {
    /// The same blocks the app would accept under section 8 with the frozen
    /// lag, except that the effort floor is dropped: it depends on the
    /// estimate being tested.
    func workoutMisses(_ input: VO2WorkoutInput, state: VO2State, plainVO2max: Double) -> WorkoutMisses? {
        guard let setup = frozenSetup(input, state: state) else { return nil }
        let selector = VO2BlockSelector(model: setup.model, profile: input.profile, readings: input.heartRates, highestRefusedReading: setup.context.highestRefusedReading)
        let selection = selector.select(prior: setup.prior.mean, effortVO2max: VO2Units.restingCost + 1e-9)
        guard !selection.comparisons.isEmpty else { return nil }
        let unscaled = selection.comparisons.map { comparison -> VO2Comparison in
            var copy = comparison
            copy.sigma = 1
            return copy
        }
        let fit = VO2WorkoutFit(model: setup.model, comparisons: unscaled, priorMean: setup.prior.mean, priorPrecision: .identity(0), correlation: 0)
        let misses = zip(unscaled, fit.predictions(setup.prior.mean)).map { $0.measured - $1 }
        let plain = plainPredictions(setup.model, comparisons: unscaled, vo2max: plainVO2max, input: input)
        return WorkoutMisses(
            climbPerKm: Self.climbPerKm(setup.model.steps), misses: misses, grades: unscaled.map(\.meanGrade),
            plainMisses: zip(unscaled, plain).map { $0.measured - $1 }
        )
    }

    struct FrozenSetup {
        var model: VO2HeartRateModel
        var prior: VO2Prior
        var context: VO2WorkoutContext
    }

    /// The per-workout terms at their starting means: δ = 0, c = 4, u at 0 or
    /// 0.05 when the surface is unknown.
    func frozenSetup(_ input: VO2WorkoutInput, state: VO2State) -> FrozenSetup? {
        let resting = VO2RestingSwitch(person: person).resting(on: input.start, state: state)
        guard let restingValue = resting.value,
              let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: input.start, calendar: calendar) else { return nil }
        let context = VO2WorkoutContext(bodyMassKg: state.weightInUse, restingHeartRate: restingValue, maxHeartRate: maximum, highestRefusedReading: person.maxHeartRate.highestRefused)
        let isRide = input.activity == .ride
        let model = VO2HeartRateModel(
            steps: VO2StepBuilder(input: input).build(),
            demandModel: VO2DemandModel(surface: input.surface, packKg: input.packKg, bodyMassKg: context.bodyMassKg),
            isRide: isRide, restingHeartRate: restingValue, maxHeartRate: maximum,
            altitudeFactor: VO2HeartRateModel.altitudeFactor(medianAltitude: input.medianAltitude),
            heat: VO2HeartRateModel.heat(temperatureCelsius: input.temperatureCelsius)
        )
        return FrozenSetup(model: model, prior: VO2Prior(input: input, belief: resting.state.belief), context: context)
    }

    /// Metres climbed per horizontal kilometre, from the steps.
    static func climbPerKm(_ steps: [VO2Step]) -> Double {
        var climb = 0.0
        var distance = 0.0
        for index in steps.indices.dropFirst() {
            distance += (steps[index].horizontalSpeed ?? 0) * VO2Units.stepSeconds
            guard let now = steps[index].altitude, let before = steps[index - 1].altitude else { continue }
            climb += max(0, now - before)
        }
        return distance > 0 ? climb / (distance / 1000) : 0
    }

    // MARK: The plain model

    static let plainLag = 60.0

    /// An unpersonalized model with a 60 s lag, the same resting and maximum
    /// heart rate and one fixed VO2max: LCDA for walking, RE3 for running and
    /// the section 5.4 cycling equation with e = 0. Every other term is at its
    /// starting mean.
    func plainPredictions(_ model: VO2HeartRateModel, comparisons: [VO2Comparison], vo2max: Double, input: VO2WorkoutInput) -> [Double] {
        let demands = model.steps.map { Self.plainDemand($0.workload, mass: model.demandModel.bodyMassKg) }
        let lags = VO2HeartRateModel.lagged(demands, steps: model.steps, timeConstant: Self.plainLag, start: VO2Units.lagStart)
        var params = VO2Vector(count: VO2Param.totalCount)
        params[.heatResponse] = 2.5
        params[.drift] = 4
        let values = model.steps.indices.map { index in
            model.heartRate(effort: model.effort(lag: lags[index], vo2max: vo2max * model.altitudeFactor), movingSeconds: model.steps[index].movingSeconds, params: params)
        }
        let trace = VO2HeartRateTrace(values: values)
        return comparisons.map { comparison in
            comparison.readings.reduce(0.0) { $0 + trace.mean(from: $1.start, to: $1.end) } / Double(comparison.readings.count)
        }
    }

    static func plainDemand(_ workload: VO2Workload, mass: Double) -> Double {
        switch workload {
        case let .foot(speed, grade, gait):
            guard speed >= VO2Units.standingSpeed else { return VO2Units.standingCost }
            return gait == .run ? VO2CostModel.run(speed: speed, grade: grade) : VO2CostModel.lcda(speed: speed, grade: grade)
        case let .ride(power): return 7 + 10.8 * power / mass
        case .standing: return VO2Units.standingCost
        case .lagStart: return VO2Units.lagStart
        }
    }

    /// The plain average of the VO2max that best fits each of the last 10
    /// used workouts before the cut-off, one at a time.
    func plainVO2max(_ run: VO2Run) -> Double {
        let used = Set(run.records.filter { $0.outcome == .used }.suffix(10).map(\.id))
        let fits = inputs.filter { used.contains($0.id) }.compactMap { bestFitVO2max($0, state: run.state) }
        return VO2Statistics.mean(fits) ?? exp(run.state.logVO2max)
    }

    /// Golden-section search over 15–90 for the fixed VO2max with the
    /// smallest squared miss on one workout.
    func bestFitVO2max(_ input: VO2WorkoutInput, state: VO2State) -> Double? {
        guard let setup = frozenSetup(input, state: state) else { return nil }
        let selector = VO2BlockSelector(model: setup.model, profile: input.profile, readings: input.heartRates, highestRefusedReading: nil)
        let comparisons = selector.select(prior: setup.prior.mean, effortVO2max: VO2Units.restingCost + 1e-9).comparisons
        guard !comparisons.isEmpty else { return nil }
        let cost: (Double) -> Double = { vo2max in
            zip(comparisons, self.plainPredictions(setup.model, comparisons: comparisons, vo2max: vo2max, input: input)).reduce(0) { $0 + pow($1.0.measured - $1.1, 2) }
        }
        return Self.goldenSection(cost, low: 15, high: 90)
    }

    static func goldenSection(_ cost: (Double) -> Double, low: Double, high: Double) -> Double {
        let ratio = (5.0.squareRoot() - 1) / 2
        var (a, b) = (low, high)
        for _ in 0 ..< 60 {
            let c = b - ratio * (b - a)
            let d = a + ratio * (b - a)
            if cost(c) < cost(d) { b = d } else { a = c }
        }
        return (a + b) / 2
    }
}
