import Foundation

/// Section 4.5: one resting heart-rate source throughout. When it has been
/// quiet for more than 90 days, the other source takes over and the effective
/// resting heart rate is carried across, so the switch is not read as a change
/// in fitness: o_new = R_old + o_old − R_new and Var(o) += 3². When o_new would
/// fall outside its range, the new source is not used and workouts wait.
struct VO2RestingSwitch {
    let person: VO2Person

    static let switchVariance = 9.0

    func resting(on day: Date, state: VO2State) -> (state: VO2State, value: Double?) {
        let source = state.restingSource ?? .appleHealthResting
        var current = state
        if let value = value(source, on: day) {
            current.restingSource = source
            current.lastRestingValue = value
            return (current, value)
        }
        let other: VO2RestingSource = source == .appleHealthResting ? .overnightLow : .appleHealthResting
        guard let newValue = value(other, on: day), let oldValue = state.lastRestingValue else { return (state, nil) }
        let offset = oldValue + state.belief.mean[.restingOffset] - newValue
        guard VO2Param.restingOffset.range.contains(offset) else { return (state, nil) }
        let index = VO2Param.restingOffset.rawValue
        current.belief.mean[.restingOffset] = offset
        current.belief.covariance[index, index] += Self.switchVariance
        current.restingSource = other
        current.lastRestingValue = newValue
        return (current, newValue)
    }

    /// The source's value on the day. A source that has not started yet
    /// gives its first later reading, as the start of the estimate does; one
    /// that started and then went quiet for more than 90 days gives none.
    private func value(_ source: VO2RestingSource, on day: Date) -> Double? {
        let readings = source == .appleHealthResting ? person.appleResting : person.overnightLows
        if let value = VO2RestingResolver.value(readings, source: source, on: day) { return value }
        guard !readings.contains(where: { $0.date <= day }), let first = readings.min(by: { $0.date < $1.date }) else { return nil }
        return VO2RestingResolver.value(readings, source: source, on: first.date)
    }
}
