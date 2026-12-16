import Foundation

extension VO2Engine {
    static let escapeStreak = 5
    static let escapeReserveShare = 0.40
    static let escapeStep = 0.95
    static let escapeFloor = 0.60
    static let escapeUsedToEnd = 3
    /// Section 14 compares the median of recent results; older ones are dropped.
    static let consistencyLimit = 50

    func processWorkout(_ summary: VO2WorkoutSummary, in run: VO2Run) -> VO2Run {
        var current = run
        guard let input = load(summary.id) else { return current }
        let before = exp(current.state.logVO2max)
        let prepared = workoutContext(input, state: current.state)
        current.state = prepared.state
        let result: VO2WorkoutResult
        switch prepared.context {
        case let .success(context):
            result = VO2WorkoutUpdater(input: input, context: context, belief: current.state.belief, effortScale: current.state.escape.loweredScale ?? 1).update()
            current.state = applying(result, input: input, context: context, to: current.state)
        case let .failure(box):
            result = .notProcessed(box.outcome)
        }
        current.records.append(VO2WorkoutRecord(
            id: summary.id, date: summary.start, outcome: result.outcome, usefulMinutes: result.usefulMinutes, vo2maxAfter: exp(current.state.logVO2max),
            vo2maxBefore: before
        ))
        return current
    }

    /// Weight in use, resting heart rate and maximum for the workout's date.
    private func workoutContext(_ input: VO2WorkoutInput, state: VO2State) -> (state: VO2State, context: Result<VO2WorkoutContext, VO2WorkoutOutcomeBox>) {
        let person = history.person
        guard person.weights.contains(where: { $0.date <= input.start }) else { return (state, .failure(.init(.notUsed(.beforeFirstWeight)))) }
        guard let age = person.age(on: input.start, calendar: calendar), VO2InputLimits.age.contains(age) else { return (state, .failure(.init(.invalidInput(.age)))) }
        let resting = VO2RestingSwitch(person: person).resting(on: input.start, state: state)
        guard let restingValue = resting.value else {
            let hasNoSource = person.appleResting.isEmpty && person.overnightLows.isEmpty
            return (resting.state, .failure(.init(hasNoSource ? .invalidInput(.restingHeartRate) : .notUsed(.restingSourceDisagrees))))
        }
        guard let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: input.start, calendar: calendar) else {
            return (resting.state, .failure(.init(.invalidInput(.maxHeartRate))))
        }
        let context = VO2WorkoutContext(
            bodyMassKg: state.weightInUse, restingHeartRate: restingValue, maxHeartRate: maximum,
            highestRefusedReading: person.maxHeartRate.highestRefused
        )
        return (resting.state, .success(context))
    }

    private func applying(_ result: VO2WorkoutResult, input: VO2WorkoutInput, context: VO2WorkoutContext, to state: VO2State) -> VO2State {
        switch result.outcome {
        case .used:
            return applyingUsed(result, input: input, context: context, to: state)
        case .tooLittleEvidence:
            return escapeAfterTooLittle(result, state: state)
        case .doesNotMatch:
            return Self.resettingEscapeStreak(state.inflatingAfterMismatch(on: input.start))
        case .solverFailure, .notUsed, .invalidInput:
            return Self.resettingEscapeStreak(state)
        }
    }

    private func applyingUsed(_ result: VO2WorkoutResult, input: VO2WorkoutInput, context: VO2WorkoutContext, to state: VO2State) -> VO2State {
        guard let solution = result.solution else { return state }
        let persistent = Array(0 ..< VO2Param.persistentCount)
        let belief = VO2Belief(
            mean: VO2Vector(values: Array(solution.params.values.prefix(VO2Param.persistentCount))),
            covariance: solution.covariance.submatrix(persistent)
        )
        var updated = state.replacingBelief(with: belief).recordingMiss(result.missRatio)
        updated.evidenceWeeks.insert(weekStart(of: input.start))
        updated.escape = escapeAfterUse(state.escape)
        updated.consistencyDifferences = Array((updated.consistencyDifferences + consistencyDifference(result, input: input, context: context, vo2max: exp(updated.logVO2max))).suffix(Self.consistencyLimit))
        return updated
    }

    private func consistencyDifference(_ result: VO2WorkoutResult, input: VO2WorkoutInput, context: VO2WorkoutContext, vo2max: Double) -> [Double] {
        guard input.activity.isWalkOrHike, let age = history.person.age(on: input.start, calendar: calendar),
              let value = VO2ConsistencyCheck.value(steps: result.steps, readings: input.heartRates, maxHeartRate: context.maxHeartRate, age: age, isFemale: history.person.isFemale)
        else { return [] }
        return [value - vo2max]
    }

    /// Section 8: five workouts in a row with too little evidence only because
    /// of the effort floor, with measured heart rate above 40 percent of
    /// reserve, lower the VO2max the floor uses.
    private func escapeAfterTooLittle(_ result: VO2WorkoutResult, state: VO2State) -> VO2State {
        var updated = state
        let compared = result.reasons.filter { $0 == .compared }.count
        guard compared + result.lowEffortOnlyCount >= VO2WorkoutUpdater.minimumComparisons, let share = result.lowEffortReserveShare else {
            updated.escape.lowEffortStreak = 0
            updated.escape.lowEffortReserveTotal = 0
            return updated
        }
        updated.escape.lowEffortStreak += 1
        updated.escape.lowEffortReserveTotal += share
        updated.escape.loweredScale = loweredScale(updated.escape, sd: state.logVO2maxVariance.squareRoot())
        return updated
    }

    private func loweredScale(_ escape: VO2EscapeState, sd: Double) -> Double? {
        if let lowered = escape.loweredScale { return max(Self.escapeFloor, lowered * Self.escapeStep) }
        let average = escape.lowEffortReserveTotal / Double(max(escape.lowEffortStreak, 1))
        guard escape.lowEffortStreak >= Self.escapeStreak, average > Self.escapeReserveShare else { return nil }
        return max(Self.escapeFloor, exp(-2 * sd))
    }

    /// Any other outcome breaks a run of low-effort workouts (section 8,
    /// "five workouts in a row").
    static func resettingEscapeStreak(_ state: VO2State) -> VO2State {
        var updated = state
        updated.escape.lowEffortStreak = 0
        updated.escape.lowEffortReserveTotal = 0
        return updated
    }

    /// The floor returns to normal once three workouts have been used.
    private func escapeAfterUse(_ escape: VO2EscapeState) -> VO2EscapeState {
        var updated = escape
        updated.lowEffortStreak = 0
        updated.lowEffortReserveTotal = 0
        guard updated.loweredScale != nil else { return updated }
        updated.usedSinceLowered += 1
        if updated.usedSinceLowered >= Self.escapeUsedToEnd { updated = VO2EscapeState() }
        return updated
    }
}

/// An outcome carried as an error so a context can fail with it.
struct VO2WorkoutOutcomeBox: Error, Sendable {
    var outcome: VO2WorkoutOutcome
    init(_ outcome: VO2WorkoutOutcome) { self.outcome = outcome }
}
