@testable import Emuqu
import Foundation

/// The population-scale simulations of section 17.2 run only when the test
/// process has `EMUQU_VO2_SIMULATION=full` (on xcodebuild,
/// `TEST_RUNNER_EMUQU_VO2_SIMULATION=full`). Each gated test returns before
/// doing anything otherwise, the convention `ThreadSanitizerCanaryTests`
/// already uses, because an `XCTSkip` would count against
/// `.ci/test_skip_budget.txt`.
enum VO2SimulationGate {
    static let variable = "EMUQU_VO2_SIMULATION"
    static let people = 40
    static let walks = 50

    static var isFull: Bool {
        ProcessInfo.processInfo.environment[variable] == "full"
    }
}

/// One processed workout, joined with what was true on its day.
struct VO2SimRecord: Sendable {
    var index: Int
    var day: Double
    var activity: VO2SimActivityKind
    var route: VO2SimRouteKind
    var outcome: VO2WorkoutOutcome
    var estimate: Double
    var truth: Double

    var error: Double { estimate - truth }
    var isUsed: Bool { outcome == .used }
}

/// Everything one simulated person's history produced.
struct VO2SimPersonResult: Sendable {
    var index: Int
    var truth: VO2SimTruth
    var problem: String?
    var finalEstimate: Double
    var finalTruth: Double
    /// σ_shown of section 13 at the end, log units.
    var shownLogSD: Double
    var state: VO2State?
    var checkpoints: [VO2Checkpoint]
    var records: [VO2SimRecord]

    var error: Double { finalEstimate - finalTruth }
    var logError: Double { log(finalTruth / finalEstimate) }
    var stateLogSD: Double { state.map { $0.logVO2maxVariance.squareRoot() } ?? .nan }
}

/// One simulated person's history, ready to build.
struct VO2SimPersonHistory {
    var truth: VO2SimTruth
    var timeline: VO2SimTimeline
    var plans: [VO2SimWorkoutPlan]
    var engine: VO2Engine
    var end: Date
}

/// Runs one simulated person through the real engine.
struct VO2SimPersonRun: Sendable {
    let scenario: VO2SimScenario
    let index: Int

    func result() -> VO2SimPersonResult {
        let setup = history()
        let finalTruth = setup.timeline.vo2max(onDay: scenario.lastDay)
        switch setup.engine.build(until: setup.end) {
        case let .failure(problem):
            return failed(setup.truth, problem: "\(problem)", finalTruth: finalTruth)
        case let .success(run):
            return summarize(run, truth: setup.truth, plans: setup.plans, timeline: setup.timeline, end: setup.end, finalTruth: finalTruth)
        }
    }

    /// The person's whole simulated history and the engine over it.
    func history() -> VO2SimPersonHistory {
        var random = VO2SimRandom(seed: VO2SimRandom.childSeed(scenario.seed, UInt64(index + 1)))
        let drawn = VO2SimTruth.draw(world: scenario.world, random: &random)
        let truth = adjustedTruth(drawn, random: &random)
        let timeline = VO2SimTimeline(scenario: scenario, start: truth.startVO2max, random: &random)
        let plans = VO2SimPlanner.plans(scenario, truth: truth, timeline: timeline, person: index, random: &random)
        let makers = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, VO2SimWorkoutMaker(truth: truth, plan: $0, sensors: scenario.sensors)) })
        let prepared = prepare(plans, makers: makers, truth: truth)
        let anchors = anchorList(truth: truth, timeline: timeline, random: &random)
        let history = VO2History(
            person: person(truth, setting: prepared.setting, timeline: timeline), workouts: prepared.summaries, anchors: anchors, waitingWorkoutIDs: []
        )
        let engine = VO2Engine(history: history, calendar: VO2SimClock.calendar) { makers[$0]?.input() }
        return VO2SimPersonHistory(truth: truth, timeline: timeline, plans: plans, engine: engine, end: VO2SimClock.date(day: scenario.lastDay + 1))
    }

    private func adjustedTruth(_ drawn: VO2SimTruth, random: inout VO2SimRandom) -> VO2SimTruth {
        var truth = drawn
        if let fixed = scenario.fixedVO2max { truth.startVO2max = fixed }
        if case let .formulaOffset(offset) = scenario.maxHeartRate {
            truth.maxHeartRate = max(truth.formulaMaximum + offset + random.normal(mean: 0, sd: 2), truth.restingMeasured + 50)
        }
        return truth
    }

    /// Summaries for the duplicate rule, and the maximum heart rate after
    /// every question the person answered, in date order. The person answers
    /// Yes when their heart really reached the number offered, and No when
    /// only an edited reading did (section 9.4: the app then asks again only
    /// about a higher one). Answering Yes rebuilds from the start with the new
    /// value, which is what one build with the final setting is.
    private func prepare(_ plans: [VO2SimWorkoutPlan], makers: [String: VO2SimWorkoutMaker], truth: VO2SimTruth) -> (summaries: [VO2WorkoutSummary], setting: VO2MaxHeartRateSetting) {
        var setting = initialSetting(truth)
        var summaries: [VO2WorkoutSummary] = []
        for plan in plans {
            guard let maker = makers[plan.id] else { continue }
            let input = maker.input()
            summaries.append(input.summary)
            let current = VO2MaxHeartRatePolicy.value(setting, birthday: birthday(truth), on: input.start, calendar: VO2SimClock.calendar) ?? truth.formulaMaximum
            guard scenario.answersMaxQuestion, let offered = VO2MaxHeartRateQuestion.offeredReading(input.heartRates, maximum: current),
                  Double(offered) > (setting.highestRefused ?? 0) else { continue }
            let reached = plan.heartRateEdit == .none ? offered : VO2MaxHeartRateQuestion.offeredReading(maker.uneditedInput().heartRates, maximum: current)
            if let reached, offered <= reached {
                setting = VO2MaxHeartRateSetting(value: offered, source: .typedOrAccepted, setOn: input.start, highestRefused: setting.highestRefused)
            } else {
                setting.highestRefused = Double(offered)
            }
        }
        return (summaries, setting)
    }

    private func initialSetting(_ truth: VO2SimTruth) -> VO2MaxHeartRateSetting {
        guard case let .known(within) = scenario.maxHeartRate else {
            return VO2MaxHeartRateSetting(value: nil, source: .ageFormula, setOn: nil, highestRefused: nil)
        }
        var random = VO2SimRandom(seed: VO2SimRandom.childSeed(scenario.seed, UInt64(index + 7_000)))
        let typed = Int((truth.maxHeartRate + random.uniform(-within ... within)).rounded())
        return VO2MaxHeartRateSetting(value: typed, source: .typedOrAccepted, setOn: VO2SimClock.date(day: -1), highestRefused: nil)
    }

    private func birthday(_ truth: VO2SimTruth) -> Date {
        VO2SimClock.birthday(age: truth.age, before: VO2SimClock.dayZero)
    }

    private func person(_ truth: VO2SimTruth, setting: VO2MaxHeartRateSetting, timeline: VO2SimTimeline) -> VO2Person {
        let target = scenario.startingEstimate ?? (timeline.vo2max(onDay: 0) + truth.bodyDataError)
        let weekly = stride(from: -28.0, through: scenario.lastDay + 14, by: 7).map { VO2SimClock.date(day: $0) }
        return VO2Person(
            birthday: birthday(truth), isFemale: truth.isFemale, setup: VO2SimBodyData.answers(truth, target: target),
            setupDate: VO2SimClock.date(day: -1), maxHeartRate: setting, medications: [],
            weights: weekly.map { VO2DatedValue(date: $0, value: truth.weightKg) },
            appleResting: weekly.map { VO2DatedValue(date: $0, value: truth.restingMeasured) }, overnightLows: []
        )
    }

    private func anchorList(truth: VO2SimTruth, timeline: VO2SimTimeline, random: inout VO2SimRandom) -> [VO2Anchor] {
        switch scenario.anchor {
        case .none:
            return []
        case let .rampTest(day):
            let observed = timeline.vo2max(onDay: day) * exp(truth.bikeOffset + truth.rampBias + random.normal(mean: 0, sd: 0.013))
            let watts = (observed - 3.5) * truth.weightKg / (1.74 * 6.12)
            return [VO2Anchor(id: "ramp", date: VO2SimClock.date(day: day, hour: 18), kind: .rampTest(watts: watts), altitudeMeters: nil)]
        case let .labTest(day):
            let measured = timeline.vo2max(onDay: day) + random.normal(mean: 0, sd: 2)
            return [VO2Anchor(id: "lab", date: VO2SimClock.date(day: day, hour: 18), kind: .labTreadmill(vo2max: measured), altitudeMeters: nil)]
        }
    }

    private func failed(_ truth: VO2SimTruth, problem: String, finalTruth: Double) -> VO2SimPersonResult {
        VO2SimPersonResult(
            index: index, truth: truth, problem: problem, finalEstimate: .nan, finalTruth: finalTruth,
            shownLogSD: .nan, state: nil, checkpoints: [], records: []
        )
    }

    private func summarize(_ run: VO2Run, truth: VO2SimTruth, plans: [VO2SimWorkoutPlan], timeline: VO2SimTimeline, end: Date, finalTruth: Double) -> VO2SimPersonResult {
        let byID = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0) })
        let records = run.records.compactMap { record -> VO2SimRecord? in
            guard let plan = byID[record.id] else { return nil }
            return VO2SimRecord(
                index: plan.index, day: plan.day, activity: plan.activity, route: plan.route, outcome: record.outcome,
                estimate: record.vo2maxAfter, truth: timeline.vo2max(onDay: plan.day)
            )
        }
        let shown = VO2Display.value(run.state, on: end, calendar: VO2SimClock.calendar, onMedication: false)
        return VO2SimPersonResult(
            index: index, truth: truth, problem: nil, finalEstimate: exp(run.state.logVO2max), finalTruth: finalTruth,
            shownLogSD: shown.logSD, state: run.state, checkpoints: run.checkpoints, records: records
        )
    }
}

/// Setup answers that make the waist equation give a chosen estimate, so the
/// body-data start is the truth plus an error of SD 5.7 (section 17.2).
enum VO2SimBodyData {
    static let frequency = 2
    static let intensity = 5
    static let duration = 1.5

    static func answers(_ truth: VO2SimTruth, target: Double) -> VO2SetupAnswers {
        let activity = Double(frequency * intensity) * duration
        let age = Double(truth.age)
        let resting = truth.restingMeasured
        let waist = truth.isFemale
            ? (74.74 - 0.247 * age + 0.198 * activity - 0.114 * resting - target) / 0.259
            : (100.27 - 0.296 * age + 0.226 * activity - 0.155 * resting - target) / 0.369
        return VO2SetupAnswers(waistCm: waist, exerciseFrequency: frequency, exerciseIntensity: intensity, exerciseDuration: duration, answeredAt: nil)
    }
}

/// Runs a population, a person per task, so the dedicated CI step uses every core.
enum VO2SimRunner {
    static func run(_ scenario: VO2SimScenario) async -> [VO2SimPersonResult] {
        await withTaskGroup(of: VO2SimPersonResult.self) { group in
            for index in 0 ..< scenario.people {
                group.addTask { VO2SimPersonRun(scenario: scenario, index: index).result() }
            }
            var results: [VO2SimPersonResult] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.index < $1.index }
        }
    }
}

/// Populations already simulated in this test process, by scenario name, so
/// several rows of a table read one simulation.
actor VO2SimCache {
    static let shared = VO2SimCache()

    private var stored: [String: [VO2SimPersonResult]] = [:]

    func results(_ scenario: VO2SimScenario) async -> [VO2SimPersonResult] {
        if let cached = stored[scenario.name] { return cached }
        let computed = await VO2SimRunner.run(scenario)
        stored[scenario.name] = computed
        return computed
    }
}
