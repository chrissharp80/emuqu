import Foundation

/// Where the estimate started (sections 7.1, 7.2 and 11), for the detail
/// view's account of how it got to today's number.
struct VO2StartSummary: Equatable, Sendable {
    /// Which body-data equation set the starting value.
    enum Basis: Equatable, Sendable {
        /// Age, sex and weight (the basic equation).
        case bodyData
        /// Age, sex, weight, waist and the activity answers (the waist equation).
        case bodyDataAndActivity
        /// The basic equation, with the waist and activity answers applied
        /// later, on the day they were given, because history began before them.
        case bodyDataThenActivity(Date)
    }

    var date: Date
    /// The starting value from body data, mL/kg/min.
    var vo2max: Double
    var basis: Basis
    var age: Int
    var isFemale: Bool
    var weightKg: Double
    /// A lab or ramp test on the start date, applied before anything else,
    /// and the value it set.
    var test: VO2Anchor?
    var afterTest: Double?
}

extension VO2Engine {
    /// The start of the estimate as the engine builds it; nil when it cannot
    /// start yet.
    func startSummary() -> VO2StartSummary? {
        let start = startDate(workouts: usableWorkouts())
        let builder = VO2Start(person: history.person, calendar: calendar)
        let beforeSetup = start < history.person.setupDate
        let started = awaitsResting(from: start) ? builder.stateAwaitingResting(on: start, hasHistoryBeforeSetup: beforeSetup)
            : builder.state(on: start, hasHistoryBeforeSetup: beforeSetup)
        guard case let .success(state) = started, let age = history.person.age(on: start, calendar: calendar) else { return nil }
        let person = history.person
        let body = VO2Body(age: age, isFemale: person.isFemale, weightKg: state.weightInUse, restingHeartRate: state.lastRestingValue ?? 0)
        let test = history.anchors.filter { $0.date == start && isApplicable($0) }.min { $0.id < $1.id }
        let afterTest = test.flatMap { anchor -> Double? in
            guard case let .success(updated) = VO2AnchorUpdate.apply(anchor, to: state) else { return nil }
            return exp(updated.logVO2max)
        }
        return VO2StartSummary(
            date: start, vo2max: exp(state.logVO2max), basis: basis(state, body: body, start: start), age: age,
            isFemale: person.isFemale, weightKg: state.weightInUse, test: afterTest == nil ? nil : test, afterTest: afterTest
        )
    }

    /// Mirrors `VO2Start.startingEstimate`: the waist equation only when its
    /// answers are complete, history did not begin before them, and the
    /// start had a resting heart rate.
    private func basis(_ state: VO2State, body: VO2Body, start: Date) -> VO2StartSummary.Basis {
        let person = history.person
        guard person.setup.hasWaistEquation else { return .bodyData }
        if start < person.setupDate { return .bodyDataThenActivity(person.setup.answeredAt ?? person.setupDate) }
        guard !state.awaitingFirstResting, VO2BodyData.waist(body, answers: person.setup) != nil else { return .bodyData }
        return .bodyDataAndActivity
    }
}
