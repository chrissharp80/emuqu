import Foundation

/// Sections 7.1, 7.2 and 11: the state on the start date, from body data.
/// Weight, age and maximum heart rate are those of that date; when there was
/// no weight or resting heart rate by then, the first one after it is used.
struct VO2Start {
    let person: VO2Person
    let calendar: Calendar

    func state(on start: Date, hasHistoryBeforeSetup: Bool) -> Result<VO2State, VO2StartProblem> {
        guard let age = person.age(on: start, calendar: calendar), VO2InputLimits.age.contains(age) else { return .failure(.missingInput(.age)) }
        guard let weight = firstValue(person.weights, from: start), VO2InputLimits.weight.contains(weight) else { return .failure(.missingInput(.weight)) }
        guard let resting = startingResting(start) else { return .failure(.missingInput(.restingHeartRate)) }
        guard let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: start, calendar: calendar) else {
            return .failure(.missingInput(.maxHeartRate))
        }
        let body = VO2Body(age: age, isFemale: person.isFemale, weightKg: weight, restingHeartRate: resting.value)
        let estimate = startingEstimate(body, hasHistoryBeforeSetup: hasHistoryBeforeSetup)
        let belief = VO2StartingBelief.belief(
            logVO2max: estimate.logValue, logSD: estimate.logSD, maxHeartRateSD: VO2MaxHeartRatePolicy.sd(person.maxHeartRate),
            maxHeartRate: maximum, restingHeartRate: resting.value
        )
        var state = VO2State(belief: belief, date: start, weightInUse: weight)
        state.restingSource = resting.source
        state.lastRestingValue = resting.value
        return .success(state)
    }

    /// Section 11: a treadmill lab test needs no resting heart rate. With
    /// none by its date the state starts without `j`, which the first reading
    /// adds (`firstRestingAfter`). The waist equation needs a resting heart
    /// rate, so the basic equation is used, as when any of its inputs is
    /// missing (section 7.2).
    func stateAwaitingResting(on start: Date, hasHistoryBeforeSetup: Bool) -> Result<VO2State, VO2StartProblem> {
        guard let age = person.age(on: start, calendar: calendar), VO2InputLimits.age.contains(age) else { return .failure(.missingInput(.age)) }
        guard let weight = firstValue(person.weights, from: start), VO2InputLimits.weight.contains(weight) else { return .failure(.missingInput(.weight)) }
        guard VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: start, calendar: calendar) != nil else {
            return .failure(.missingInput(.maxHeartRate))
        }
        let basic = VO2BodyData.basic(VO2Body(age: age, isFemale: person.isFemale, weightKg: weight, restingHeartRate: 0))
        let logSD = person.setup.hasWaistEquation && hasHistoryBeforeSetup ? VO2BodyData.historyStartLogSD : basic.logSD
        var state = VO2State(belief: VO2StartingBelief.belief(logVO2max: basic.logValue, logSD: logSD, doubt: 0), date: start, weightInUse: weight)
        state.awaitingFirstResting = true
        return .success(state)
    }

    /// True when a resting heart rate is known on `day` from either source.
    func hasResting(on day: Date) -> Bool {
        VO2RestingResolver.value(person.appleResting, source: .appleHealthResting, on: day) != nil
            || VO2RestingResolver.value(person.overnightLows, source: .overnightLow, on: day) != nil
    }

    /// The first resting heart rate after `start`, Apple Health's ahead of the
    /// overnight low as at the start, with its date.
    func firstRestingAfter(_ start: Date) -> (date: Date, value: Double, source: VO2RestingSource)? {
        for (readings, source) in [(person.appleResting, VO2RestingSource.appleHealthResting), (person.overnightLows, .overnightLow)] {
            guard let first = readings.filter({ $0.date > start }).min(by: { $0.date < $1.date }),
                  let value = VO2RestingResolver.value(readings, source: source, on: first.date) else { continue }
            return (first.date, value, source)
        }
        return nil
    }

    /// The basic equation with log SD 0.30 when the waist was answered after
    /// history began; the waist equation when there is no earlier history;
    /// otherwise the basic equation with its own SD.
    func startingEstimate(_ body: VO2Body, hasHistoryBeforeSetup: Bool) -> (logValue: Double, logSD: Double) {
        let basic = VO2BodyData.basic(body)
        if person.setup.hasWaistEquation, hasHistoryBeforeSetup { return (basic.logValue, VO2BodyData.historyStartLogSD) }
        if person.setup.hasWaistEquation, let waist = VO2BodyData.waist(body, answers: person.setup) { return (waist.logValue, waist.logSD) }
        return (basic.logValue, basic.logSD)
    }

    /// The later waist observation of section 7.2, on the setup date.
    func waistObservation(on day: Date, weight: Double, resting: Double) -> (date: Date, logValue: Double, logVariance: Double)? {
        guard person.setup.hasWaistEquation, let age = person.age(on: day, calendar: calendar) else { return nil }
        let body = VO2Body(age: age, isFemale: person.isFemale, weightKg: weight, restingHeartRate: resting)
        guard let waist = VO2BodyData.waist(body, answers: person.setup) else { return nil }
        let sd = VO2BodyData.widenedLogSD(waist: waist)
        return (day, waist.logValue, sd * sd)
    }

    private func startingResting(_ start: Date) -> (value: Double, source: VO2RestingSource)? {
        if let value = firstResting(person.appleResting, source: .appleHealthResting, from: start) { return (value, .appleHealthResting) }
        if let value = firstResting(person.overnightLows, source: .overnightLow, from: start) { return (value, .overnightLow) }
        return nil
    }

    private func firstResting(_ readings: [VO2DatedValue], source: VO2RestingSource, from start: Date) -> Double? {
        if let value = VO2RestingResolver.value(readings, source: source, on: start) { return value }
        guard let first = readings.filter({ $0.date > start }).min(by: { $0.date < $1.date }) else { return nil }
        return VO2RestingResolver.value(readings, source: source, on: first.date)
    }

    /// The stable weight on the day, or the first reading after it.
    private func firstValue(_ readings: [VO2DatedValue], from start: Date) -> Double? {
        if let stable = VO2WeightSchedule.stableWeight(readings, on: start) { return stable }
        return readings.filter { $0.date > start }.min { $0.date < $1.date }?.value
    }
}
