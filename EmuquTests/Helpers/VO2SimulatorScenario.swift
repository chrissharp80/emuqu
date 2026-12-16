@testable import Emuqu
import Foundation

/// How the maximum heart rate in use relates to the truth.
enum VO2SimMaxPlan: Sendable, Equatable {
    /// The setting is blank, so the age formula is used.
    case ageFormula
    /// The setting is typed in, within this many bpm of the truth.
    case known(within: Double)
    /// The setting is blank and the true maximum sits this far from the formula.
    case formulaOffset(Double)
}

/// An anchor to apply, and on which day.
enum VO2SimAnchorPlan: Sendable, Equatable {
    case none
    case rampTest(day: Double)
    case labTest(day: Double)
}

/// A linear change in log units over some days, then held.
struct VO2SimRamp: Sendable, Equatable {
    var logChange: Double
    var days: Double

    static let none = VO2SimRamp(logChange: 0, days: 1)

    func value(_ day: Double) -> Double {
        logChange * min(max(day / days, 0), 1)
    }
}

/// One population to simulate (section 17.2). The defaults are World A.
struct VO2SimScenario: Sendable {
    var name: String
    var world = VO2SimWorld.a
    var seed: UInt64
    var people = VO2SimulationGate.people
    var workouts = VO2SimulationGate.walks
    var daysBetween = 3.0
    var minutes: ClosedRange<Double> = 35 ... 80
    var hillyShare = 0.6
    var hardShare = 0.2
    var stopShare = 0.5
    /// Activities in turn, one per workout.
    var schedule: [VO2SimActivityKind] = [.walk]
    var maxHeartRate = VO2SimMaxPlan.ageFormula
    var anchor = VO2SimAnchorPlan.none
    var sensors = VO2SimSensors()
    /// True VO2max wanders 0.8 percent per √day.
    var dailyDrift = 0.008
    var fitnessChange = VO2SimRamp.none
    var economyChange = VO2SimRamp.none
    /// A body-data estimate fixed for everyone, in place of truth plus error.
    var startingEstimate: Double?
    var fixedVO2max: Double?
    /// Steady walks at one grade, holding these shares of true reserve in turn.
    var steadyShares: [Double] = []
    var steadyGrade = 6.0
    var coasting = false
    /// Workouts whose heart rate is edited, and how.
    var editedWorkouts: Range<Int> = 0 ..< 0
    var edit = VO2SimHeartRateEdit.none
    /// Every n-th workout carries bursts of false heart rate.
    var falseHeartRateEvery: Int?
    /// The simulated person answers Yes when a strap reading beats the maximum.
    var answersMaxQuestion = true

    var lastDay: Double { Double(max(workouts - 1, 0)) * daysBetween }

    /// The same scenario under another name, seed kept, so two variants
    /// simulate the same people.
    func variant(_ suffix: String, _ change: (inout VO2SimScenario) -> Void) -> VO2SimScenario {
        var copy = self
        copy.name = name + "-" + suffix
        change(&copy)
        return copy
    }
}

/// True VO2max and economy on any day: a random walk of 0.8 percent per
/// √day plus any planned change.
struct VO2SimTimeline: Sendable {
    let start: Double
    let walk: [Double]
    let fitness: VO2SimRamp
    let economy: VO2SimRamp

    init(scenario: VO2SimScenario, start: Double, random: inout VO2SimRandom) {
        self.start = start
        fitness = scenario.fitnessChange
        economy = scenario.economyChange
        var total = 0.0
        var steps = [0.0]
        for _ in 0 ... Int(scenario.lastDay) + 2 {
            total += random.normal(mean: 0, sd: scenario.dailyDrift)
            steps.append(total)
        }
        walk = steps
    }

    func vo2max(onDay day: Double) -> Double {
        let index = min(max(Int(day.rounded(.down)), 0), walk.count - 1)
        return start * exp(walk[index] + fitness.value(day))
    }

    func economyShift(onDay day: Double) -> Double {
        economy.value(day)
    }
}

/// Dates and the calendar every simulation and fixture shares: a Gregorian
/// calendar in UTC with weeks from Monday, and day 0 on a Monday.
enum VO2SimClock {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 2
        return calendar
    }()

    /// Midnight UTC on Monday 1 January 2024.
    static let dayZero = Date(timeIntervalSince1970: 1_704_067_200)

    static func date(day: Double, hour: Double = 0) -> Date {
        dayZero.addingTimeInterval(day * 86_400 + hour * 3600)
    }

    static func birthday(age: Int, before day: Date) -> Date {
        calendar.date(byAdding: .year, value: -age, to: day.addingTimeInterval(-100 * 86_400)) ?? day
    }
}

/// Builds one simulated workout's recording from its plan.
struct VO2SimWorkoutMaker: Sendable {
    let truth: VO2SimTruth
    let plan: VO2SimWorkoutPlan
    let sensors: VO2SimSensors

    var start: Date { VO2SimClock.date(day: plan.day, hour: 8) }

    /// The same recording with the heart's own rate, before any edit.
    func uneditedInput() -> VO2WorkoutInput {
        var unedited = plan
        unedited.heartRateEdit = .none
        return VO2SimWorkoutMaker(truth: truth, plan: unedited, sensors: sensors).input()
    }

    func input() -> VO2WorkoutInput {
        var random = VO2SimRandom(seed: plan.seed)
        let motion = VO2SimMotionMaker(truth: truth, plan: plan).make(random: &random)
        var heartRandom = VO2SimRandom(seed: VO2SimRandom.childSeed(plan.seed, 1))
        let temperature = heartRandom.uniform(5 ... 25)
        let heart = VO2SimHeart(
            truth: truth, vo2max: plan.activity == .ride ? plan.vo2max * exp(truth.bikeOffset) : plan.vo2max,
            dayOffset: heartRandom.normal(mean: 0, sd: 3.5), drift: heartRandom.normal(mean: 4, sd: 2),
            heat: VO2HeartRateModel.heat(temperatureCelsius: temperature), descentExtra: heartRandom.uniform(4 ... 14)
        )
        var rates = heart.heartRates(motion, random: &heartRandom)
        var editRandom = VO2SimRandom(seed: VO2SimRandom.childSeed(plan.seed, 2))
        plan.heartRateEdit.apply(&rates, motion: motion, random: &editRandom)
        let recorder = VO2SimRecorder(sensors: sensors, seed: VO2SimRandom.childSeed(plan.seed, 3))
        return recorder.input(id: plan.id, start: start, plan: plan, motion: motion, heartRates: rates, temperature: temperature)
    }
}

/// The plans of one simulated person.
enum VO2SimPlanner {
    static func plans(_ scenario: VO2SimScenario, truth: VO2SimTruth, timeline: VO2SimTimeline, person: Int, random: inout VO2SimRandom) -> [VO2SimWorkoutPlan] {
        (0 ..< scenario.workouts).map { index in
            let day = Double(index) * scenario.daysBetween
            let steady = scenario.steadyShares.isEmpty ? nil : scenario.steadyShares[index % scenario.steadyShares.count]
            let route: VO2SimRouteKind = steady != nil ? .constant(scenario.steadyGrade) : (random.chance(scenario.hillyShare) ? .hilly : .flat)
            var edit = scenario.editedWorkouts.contains(index) ? scenario.edit : .none
            if let every = scenario.falseHeartRateEvery, index % every == every - 1 { edit.falseBursts = true }
            return VO2SimWorkoutPlan(
                index: index, id: "p\(person)-w\(index)", day: day, activity: scenario.schedule[index % scenario.schedule.count],
                route: route, isHard: random.chance(scenario.hardShare), hasStops: random.chance(scenario.stopShare),
                minutes: random.uniform(scenario.minutes), seed: random.next(), vo2max: timeline.vo2max(onDay: day),
                economyShift: timeline.economyShift(onDay: day), steadyShare: steady, coasting: scenario.coasting, heartRateEdit: edit
            )
        }
    }
}
