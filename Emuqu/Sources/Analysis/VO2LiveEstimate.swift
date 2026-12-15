import Foundation

/// What the screen shows during a workout (section 10).
enum VO2LiveReading: Equatable, Sendable {
    /// Fewer than 20 qualifying blocks, or a failed solve: the stored estimate.
    case collecting(stored: VO2DisplayValue)
    /// The live number, its range and the useful minutes so far.
    case live(VO2DisplayValue, usefulMinutes: Double)
    /// Heart rate does not match the effort: the stored estimate, range widened by a quarter.
    case doesNotMatch(stored: VO2DisplayValue)
}

/// Section 10: every 15 s the solve reruns on all blocks so far, starting
/// from the state stored before the workout, so nothing is counted twice.
struct VO2LiveEstimate {
    let state: VO2State
    let context: VO2WorkoutContext
    let calendar: Calendar

    static let mismatchWidening = 1.25

    func reading(for partial: VO2WorkoutInput, at now: Date) -> VO2LiveReading {
        let stored = VO2Display.value(state, on: now, calendar: calendar, onMedication: false)
        let result = VO2WorkoutUpdater(input: partial, context: context, belief: state.belief, effortScale: state.escape.loweredScale ?? 1).update()
        switch result.outcome {
        case .used:
            guard let solution = result.solution else { return .collecting(stored: stored) }
            return .live(liveValue(solution, stored: stored), usefulMinutes: result.usefulMinutes)
        case .doesNotMatch:
            return .doesNotMatch(stored: widened(stored))
        case .tooLittleEvidence, .solverFailure, .notUsed, .invalidInput:
            return .collecting(stored: stored)
        }
    }

    private func liveValue(_ solution: VO2Solution, stored: VO2DisplayValue) -> VO2DisplayValue {
        var copy = state
        copy.belief = VO2Belief(
            mean: VO2Vector(values: Array(solution.params.values.prefix(VO2Param.persistentCount))),
            covariance: solution.covariance.submatrix(Array(0 ..< VO2Param.persistentCount))
        )
        var value = VO2Display.value(copy, on: copy.date, calendar: calendar, onMedication: false)
        value.stage = stored.stage
        return value
    }

    private func widened(_ value: VO2DisplayValue) -> VO2DisplayValue {
        let spread = value.logSD * Self.mismatchWidening
        let median = log(value.vo2max)
        return VO2DisplayValue(vo2max: value.vo2max, lower: exp(median - spread), upper: exp(median + spread), logSD: spread, stage: value.stage)
    }
}
