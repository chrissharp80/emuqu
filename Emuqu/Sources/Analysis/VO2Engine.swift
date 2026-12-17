import Foundation

/// The person-level inputs, as typed in or read from Apple Health.
struct VO2Person: Codable, Equatable, Sendable {
    var birthday: Date?
    var isFemale: Bool
    var setup: VO2SetupAnswers
    /// The day the feature was first used.
    var setupDate: Date
    var maxHeartRate: VO2MaxHeartRateSetting
    var medications: [VO2MedicationPeriod]
    var weights: [VO2DatedValue]
    var appleResting: [VO2DatedValue]
    var overnightLows: [VO2DatedValue]

    func age(on day: Date, calendar: Calendar) -> Int? {
        birthday.flatMap { MaxHeartRate.age(from: $0, to: day, calendar: calendar) }
    }

    func isExcludedByMedication(_ day: Date) -> Bool { medications.contains { $0.excludes(day) } }
    func isOnMedication(_ day: Date) -> Bool { medications.contains { $0.isCurrent(on: day) } }
}

/// Everything that changes the estimate, in the order it happened.
struct VO2History: Sendable {
    var person: VO2Person
    var workouts: [VO2WorkoutSummary]
    var anchors: [VO2Anchor]
    /// Workouts waiting for an answer about maximum heart rate (section 9.4).
    var waitingWorkoutIDs: Set<String>
}

/// A weekly checkpoint to replay from (section 11).
struct VO2Checkpoint: Codable, Equatable, Sendable {
    var weekStart: Date
    var state: VO2State
    var trend: [VO2TrendReading]
}

/// One processed workout, as stored and shown after it (sections 13 and 15).
struct VO2WorkoutRecord: Codable, Equatable, Sendable {
    var id: String
    var date: Date
    var outcome: VO2WorkoutOutcome
    var usefulMinutes: Double
    var vo2maxAfter: Double
    /// The estimate just before this workout, so its own change is shown
    /// apart from weight shifts and setup answers dated between workouts.
    /// Nil in a record stored before it was kept.
    var vo2maxBefore: Double?
}

/// The result of processing history up to a day.
struct VO2Run: Sendable {
    var state: VO2State
    var checkpoints: [VO2Checkpoint]
    var records: [VO2WorkoutRecord]
    var trend: [VO2TrendReading]
}

/// Why the estimate cannot start.
enum VO2StartProblem: Error, Equatable, Sendable {
    case missingInput(VO2InputField)
}

/// Sections 7 to 13 over a whole history: the pure engine the coordinator
/// calls. Workouts are loaded one at a time through `load` and released
/// before the next.
struct VO2Engine {
    let history: VO2History
    let calendar: Calendar
    let load: (String) -> VO2WorkoutInput?

    /// From the beginning (section 11).
    func build(until day: Date) -> Result<VO2Run, VO2StartProblem> {
        let kept = usableWorkouts()
        let start = startDate(workouts: kept)
        let builder = VO2Start(person: history.person, calendar: calendar)
        let beforeSetup = start < history.person.setupDate
        let started = awaitsResting(from: start) ? builder.stateAwaitingResting(on: start, hasHistoryBeforeSetup: beforeSetup)
            : builder.state(on: start, hasHistoryBeforeSetup: beforeSetup)
        switch started {
        case let .failure(problem): return .failure(problem)
        case let .success(initial):
            let run = VO2Run(state: initial, checkpoints: [], records: [], trend: [])
            return .success(process(run, events: events(from: start, until: day, workouts: kept, startingWeight: initial.weightInUse)))
        }
    }

    /// From a checkpoint, replaying forward.
    func resume(from checkpoint: VO2Checkpoint, until day: Date) -> VO2Run {
        advance(VO2Run(state: checkpoint.state, checkpoints: [checkpoint], records: [], trend: checkpoint.trend), after: checkpoint.weekStart, until: day)
    }

    /// Carries a run on from the last event it processed, up to `day`, so
    /// history can be processed in batches and each batch saved.
    func advance(_ run: VO2Run, after previous: Date, until day: Date) -> VO2Run {
        let all = events(from: previous, until: day, workouts: usableWorkouts(), startingWeight: run.state.weightInUse)
        return process(run, events: all.filter { $0.date > previous })
    }

    /// Duplicates removed (a workout supplied twice counts once), medication
    /// dates and waiting workouts left out.
    func usableWorkouts() -> [VO2WorkoutSummary] {
        let kept = VO2Duplicates.kept(history.workouts)
        var seen: Set<String> = []
        return history.workouts
            .filter { kept.contains($0.id) && !history.waitingWorkoutIDs.contains($0.id) && !history.person.isExcludedByMedication($0.start) }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
            .filter { seen.insert($0.id).inserted }
    }

    /// The earliest usable workout or test, or the setup date when there is neither.
    func startDate(workouts: [VO2WorkoutSummary]) -> Date {
        let candidates = workouts.map(\.start) + history.anchors.filter(isApplicable).map(\.date)
        return candidates.min() ?? history.person.setupDate
    }

    /// Section 11: the estimate starts on a treadmill lab test with no resting
    /// heart rate by its date.
    func awaitsResting(from start: Date) -> Bool {
        let startsOnLab = history.anchors.contains { anchor in
            guard case .labTreadmill = anchor.kind else { return false }
            return anchor.date == start && isApplicable(anchor)
        }
        return startsOnLab && !VO2Start(person: history.person, calendar: calendar).hasResting(on: start)
    }

    /// A test whose own value is out of range is never applied, so it cannot
    /// set where the estimate starts either.
    func isApplicable(_ anchor: VO2Anchor) -> Bool {
        let weights = history.person.weights
        let mass = VO2WeightSchedule.stableWeight(weights, on: anchor.date) ?? weights.min { $0.date < $1.date }?.value
        guard let mass else { return false }
        return VO2AnchorUpdate.observation(anchor, massKg: mass) != nil
    }

    private func process(_ run: VO2Run, events: [VO2Event]) -> VO2Run {
        var current = run
        for event in events {
            current.state = current.state.advanced(to: event.date)
            current = apply(event, to: current)
        }
        return current
    }
}
