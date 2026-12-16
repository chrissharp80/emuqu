import Foundation

/// One dated change to the estimate. Events with the same timestamp run in
/// this order: weight shift, first resting heart rate, body data, anchor,
/// workout, weekly snapshot
/// (elapsed time is always committed first).
struct VO2Event: Sendable {
    enum Kind: Sendable {
        case weightShift(Double)
        /// Section 11: adds `j` after a treadmill lab start without one.
        case firstResting(value: Double, source: VO2RestingSource, doubt: Double)
        case bodyData(logValue: Double, logVariance: Double)
        case anchor(VO2Anchor)
        case workout(VO2WorkoutSummary)
        case weeklySnapshot

        var order: Int {
            switch self {
            case .weightShift: 1
            case .firstResting: 2
            case .bodyData: 3
            case .anchor: 4
            case .workout: 5
            case .weeklySnapshot: 6
            }
        }
    }

    var date: Date
    var kind: Kind
}

extension VO2Engine {
    func events(from start: Date, until day: Date, workouts: [VO2WorkoutSummary], startingWeight: Double) -> [VO2Event] {
        let weights = VO2WeightSchedule.changes(history.person.weights, from: start, through: day, calendar: calendar, startingWeight: startingWeight)
        var all = weights.map { VO2Event(date: $0.date, kind: .weightShift($0.value)) }
        all += history.anchors.filter { $0.date >= start && $0.date <= day }.map { VO2Event(date: $0.date, kind: .anchor($0)) }
        all += workouts.filter { $0.start >= start && $0.start <= day }.map { VO2Event(date: $0.start, kind: .workout($0)) }
        all += weekStarts(after: start, through: day).map { VO2Event(date: $0, kind: .weeklySnapshot) }
        if let observation = waistObservation(start: start, day: day, startingWeight: startingWeight) { all.append(observation) }
        if let resting = firstRestingEvent(start: start, day: day) { all.append(resting) }
        return all.sorted { ($0.date, $0.kind.order) < ($1.date, $1.kind.order) }
    }

    /// The waist equation applies once, on the setup date, when history began
    /// before setup (section 7.2).
    private func waistObservation(start: Date, day: Date, startingWeight: Double) -> VO2Event? {
        let person = history.person
        let date = person.setup.answeredAt ?? person.setupDate
        let historyStart = startDate(workouts: usableWorkouts())
        guard historyStart < person.setupDate, date >= start, date <= day else { return nil }
        let weight = VO2WeightSchedule.stableWeight(person.weights, on: date) ?? startingWeight
        let resting = VO2RestingResolver.value(person.appleResting, source: .appleHealthResting, on: date)
            ?? VO2RestingResolver.value(person.overnightLows, source: .overnightLow, on: date)
        guard let resting, let observation = VO2Start(person: person, calendar: calendar).waistObservation(on: date, weight: weight, resting: resting) else { return nil }
        return VO2Event(date: observation.date, kind: .bodyData(logValue: observation.logValue, logVariance: observation.logVariance))
    }

    /// When the history starts on a treadmill lab test with no resting heart
    /// rate, the first reading after it adds `j` (section 11), on its date or
    /// before the first workout if that comes sooner, since a workout is
    /// processed only once a resting heart rate is known.
    private func firstRestingEvent(start: Date, day: Date) -> VO2Event? {
        let person = history.person
        let workouts = usableWorkouts()
        let historyStart = startDate(workouts: workouts)
        guard awaitsResting(from: historyStart), let first = VO2Start(person: person, calendar: calendar).firstRestingAfter(historyStart) else { return nil }
        let date = min(first.date, workouts.first { $0.start > historyStart }?.start ?? first.date)
        guard date >= start, date <= day,
              let maximum = VO2MaxHeartRatePolicy.value(person.maxHeartRate, birthday: person.birthday, on: date, calendar: calendar),
              maximum > first.value else { return nil }
        let doubt = VO2StartingBelief.maxHeartRateDoubt(sd: VO2MaxHeartRatePolicy.sd(person.maxHeartRate), maxHeartRate: maximum, restingHeartRate: first.value)
        return VO2Event(date: date, kind: .firstResting(value: first.value, source: first.source, doubt: doubt))
    }

    func weekStarts(after start: Date, through day: Date) -> [Date] {
        guard var week = calendar.dateInterval(of: .weekOfYear, for: start)?.start else { return [] }
        var result: [Date] = []
        while let next = calendar.date(byAdding: .weekOfYear, value: 1, to: week), next <= day {
            result.append(next)
            week = next
        }
        return result
    }

    func weekStart(of day: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
    }

    func apply(_ event: VO2Event, to run: VO2Run) -> VO2Run {
        var current = run
        switch event.kind {
        case let .weightShift(weight):
            current.state = current.state.shiftingWeight(to: weight)
        case let .firstResting(value, source, doubt):
            current.state = current.state.receivingFirstResting(value, source: source, doubt: doubt)
        case let .bodyData(value, variance):
            let updated = VO2AnchorUpdate.josephUpdate(current.state.belief, row: VO2AnchorUpdate.row([.logVO2max]), value: value, variance: variance)
            current.state = current.state.replacingBelief(with: updated)
        case let .anchor(anchor):
            current.state = applyAnchor(anchor, to: current.state)
        case let .workout(summary):
            current = processWorkout(summary, in: current)
        case .weeklySnapshot:
            current = takeWeeklySnapshot(event.date, in: current)
        }
        return current
    }

    private func applyAnchor(_ anchor: VO2Anchor, to state: VO2State) -> VO2State {
        guard case var .success(updated) = VO2AnchorUpdate.apply(anchor, to: state) else { return state }
        updated.evidenceWeeks.insert(weekStart(of: anchor.date))
        return updated
    }

    /// Two years of weekly checkpoints; a change older than that rebuilds
    /// from the beginning (section 11).
    static let checkpointLimit = 104

    /// The weekly trend check, then the snapshot and a checkpoint.
    private func takeWeeklySnapshot(_ weekStart: Date, in run: VO2Run) -> VO2Run {
        var current = run
        let checked = VO2Trend.weeklyCheck(current.state, weekStart: weekStart, calendar: calendar)
        current.state = checked.state.takingSnapshot(at: weekStart)
        current.trend = checked.readings
        current.checkpoints = Array((current.checkpoints + [VO2Checkpoint(weekStart: weekStart, state: current.state, trend: current.trend)]).suffix(Self.checkpointLimit))
        return current
    }
}
