@testable import Emuqu
import Foundation

/// Small hand-built inputs for the VO2max engine's equation and behavior
/// tests: states, steps, readings, people and recordings with exact sensors.
enum VO2Fixtures {
    static var calendar: Calendar { VO2SimClock.calendar }

    static func date(day: Double, hour: Double = 0) -> Date {
        VO2SimClock.date(day: day, hour: hour)
    }

    /// The default starting state of section 7.1 around a chosen VO2max.
    static func belief(vo2max: Double = 42, logSD: Double = 0.15, maxHeartRate: Double = 180, resting: Double = 60) -> VO2Belief {
        VO2StartingBelief.belief(logVO2max: log(vo2max), logSD: logSD, maxHeartRateSD: 10, maxHeartRate: maxHeartRate, restingHeartRate: resting)
    }

    /// A full parameter vector: the belief plus the three per-workout terms.
    static func parameters(_ belief: VO2Belief, dayOffset: Double = 0, drift: Double = 4, costOffset: Double = 0) -> VO2Vector {
        VO2Vector(values: belief.mean.values + [dayOffset, drift, costOffset])
    }

    static func state(vo2max: Double = 42, logSD: Double = 0.15, day: Double = 0, weightKg: Double = 75) -> VO2State {
        VO2State(belief: belief(vo2max: vo2max, logSD: logSD), date: date(day: day), weightInUse: weightKg)
    }

    /// A measured, moving step with no quality flag.
    static func step(_ index: Int, workload: VO2Workload, grade: Double = 0) -> VO2Step {
        VO2Step(
            time: Double(index) * VO2Units.stepSeconds, workload: workload, horizontalSpeed: nil, grade: grade, gradeSD: 0.5, gait: .walk,
            cadence: nil, power: nil, altitude: nil, isFilled: false, isDoubtful: false, isStanding: false, isPaused: false,
            restartsLag: false, movingSeconds: Double(index) * VO2Units.stepSeconds, blockFlag: false
        )
    }

    static func climb(steps: Int, speed: Double, grade: Double) -> [VO2Step] {
        (0 ..< steps).map { step($0, workload: .foot(speed: speed, grade: grade, gait: .walk), grade: grade) }
    }

    static func model(_ steps: [VO2Step], resting: Double = 60, maximum: Double = 180, surface: VO2Surface = .road, altitudeFactor: Double = 1) -> VO2HeartRateModel {
        VO2HeartRateModel(
            steps: steps, demandModel: VO2DemandModel(surface: surface, packKg: 0, bodyMassKg: 75), isRide: false,
            restingHeartRate: resting, maxHeartRate: maximum, altitudeFactor: altitudeFactor, heat: 0
        )
    }

    /// Per-second strap readings over [from, to).
    static func strap(from: Int, to: Int, bpm: Double, wrist: Bool = false) -> [VO2HeartRateReading] {
        (from ..< to).map { VO2HeartRateReading(start: Double($0), end: Double($0), bpm: bpm, isWrist: wrist, correctedBeatShare: nil) }
    }

    static func context(weightKg: Double = 75, resting: Double = 60, maximum: Double = 180, refused: Double? = nil) -> VO2WorkoutContext {
        VO2WorkoutContext(bodyMassKg: weightKg, restingHeartRate: resting, maxHeartRate: maximum, highestRefusedReading: refused)
    }

    /// A recording from per-second true speed, grade and heart rate, with
    /// exact sensors.
    static func input(
        id: String = "fixture", day: Double = 0, activity: VO2Activity = .walk, speeds: [Double], grades: [Double], heartRates: [Double],
        cadence: Double? = nil
    ) -> VO2WorkoutInput {
        var input = recorded(id: id, day: day, speeds: speeds, grades: grades, heartRates: heartRates, sensors: .exact)
        input.activity = activity
        input.surfaceTag = activity == .walk ? .road : nil
        if let cadence {
            input.cadence = speeds.indices.filter { speeds[$0] >= VO2Units.standingSpeed }.map { VO2TimedValue(time: Double($0), value: cadence) }
        }
        return input
    }

    /// A road walk recorded with the given sensors.
    static func recorded(id: String = "fixture", day: Double = 0, speeds: [Double], grades: [Double], heartRates: [Double], sensors: VO2SimSensors) -> VO2WorkoutInput {
        let plan = VO2SimWorkoutPlan(
            index: 0, id: id, day: day, activity: .walk, route: .flat, isHard: false, hasStops: false, minutes: Double(speeds.count) / 60,
            seed: 1, vo2max: 42, economyShift: 0, steadyShare: nil, coasting: false, heartRateEdit: .none
        )
        let motion = VO2SimMotion(grades: grades, speeds: speeds, gaits: Array(repeating: .walk, count: speeds.count), power: [], demands: Array(repeating: 0, count: speeds.count))
        let recorder = VO2SimRecorder(sensors: sensors, seed: 7)
        return recorder.input(id: id, start: date(day: day, hour: 8), plan: plan, motion: motion, heartRates: heartRates, temperature: nil)
    }

    /// A short walk that the engine records but never solves: too few
    /// blocks are past the warm-up to reach 20.
    static func shortWalk(id: String, day: Double) -> VO2WorkoutInput {
        let seconds = 360
        return input(
            id: id, day: day, speeds: Array(repeating: 1.3, count: seconds), grades: Array(repeating: 5, count: seconds),
            heartRates: Array(repeating: 120, count: seconds)
        )
    }

    static func person(
        age: Int = 40, isFemale: Bool = false, weights: [VO2DatedValue]? = nil, resting: Double = 60, setupDay: Double = 0,
        maxHeartRate: VO2MaxHeartRateSetting = VO2MaxHeartRateSetting(value: nil, source: .ageFormula, setOn: nil, highestRefused: nil)
    ) -> VO2Person {
        let weekly = stride(from: -400.0, through: 800, by: 7).map { date(day: $0) }
        return VO2Person(
            birthday: VO2SimClock.birthday(age: age, before: VO2SimClock.dayZero), isFemale: isFemale,
            setup: VO2SetupAnswers(waistCm: nil, exerciseFrequency: nil, exerciseIntensity: nil, exerciseDuration: nil, answeredAt: nil),
            setupDate: date(day: setupDay), maxHeartRate: maxHeartRate, medications: [],
            weights: weights ?? weekly.map { VO2DatedValue(date: $0, value: 75) },
            appleResting: weekly.map { VO2DatedValue(date: $0, value: resting) }, overnightLows: []
        )
    }

    static func history(_ person: VO2Person, inputs: [VO2WorkoutInput] = [], anchors: [VO2Anchor] = [], waiting: Set<String> = []) -> VO2History {
        VO2History(person: person, workouts: inputs.map(\.summary), anchors: anchors, waitingWorkoutIDs: waiting)
    }

    static func engine(_ history: VO2History, inputs: [VO2WorkoutInput] = []) -> VO2Engine {
        let byID = Dictionary(inputs.map { ($0.id, $0) }) { first, _ in first }
        return VO2Engine(history: history, calendar: calendar) { byID[$0] }
    }

    static func labTest(id: String, day: Double, vo2max: Double) -> VO2Anchor {
        VO2Anchor(id: id, date: date(day: day, hour: 12), kind: .labTreadmill(vo2max: vo2max), altitudeMeters: nil)
    }

    static func rampTest(id: String, day: Double, watts: Double) -> VO2Anchor {
        VO2Anchor(id: id, date: date(day: day, hour: 12), kind: .rampTest(watts: watts), altitudeMeters: nil)
    }

    /// Steps, model and section 8's selection for a recording, built the way
    /// the updater builds them, without the solve.
    static func selection(_ input: VO2WorkoutInput, context: VO2WorkoutContext = VO2Fixtures.context(), belief: VO2Belief = VO2Fixtures.belief()) -> VO2FixtureSelection {
        let steps = VO2StepBuilder(input: input).build()
        let isRide = input.activity == .ride
        let model = VO2HeartRateModel(
            steps: steps, demandModel: VO2DemandModel(surface: input.surface, packKg: input.packKg, bodyMassKg: context.bodyMassKg),
            isRide: isRide, restingHeartRate: context.restingHeartRate, maxHeartRate: context.maxHeartRate,
            altitudeFactor: VO2HeartRateModel.altitudeFactor(medianAltitude: input.medianAltitude),
            heat: VO2HeartRateModel.heat(temperatureCelsius: input.temperatureCelsius)
        )
        let prior = VO2Prior(input: input, belief: belief)
        let selector = VO2BlockSelector(model: model, profile: input.profile, readings: input.heartRates, highestRefusedReading: context.highestRefusedReading)
        let selection = selector.select(prior: prior.mean, effortVO2max: model.effectiveVO2max(prior.mean))
        return VO2FixtureSelection(steps: steps, model: model, prior: prior.mean, selection: selection)
    }
}

/// What `VO2Fixtures.selection` returns.
struct VO2FixtureSelection {
    var steps: [VO2Step]
    var model: VO2HeartRateModel
    var prior: VO2Vector
    var selection: VO2BlockSelection

    /// Start time of each compared block, seconds.
    var comparedBlockStarts: [Double] {
        selection.comparisons.map { Double($0.block * VO2Units.stepsPerBlock) * VO2Units.stepSeconds }
    }

    func blockStart(_ block: Int) -> Double {
        Double(block * VO2Units.stepsPerBlock) * VO2Units.stepSeconds
    }
}
