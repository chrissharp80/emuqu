@testable import Emuqu
import Foundation

/// What a simulated workout is.
enum VO2SimActivityKind: String, Sendable {
    case walk
    case run
    case ride
}

/// The terrain of a simulated route (section 17.2, Generator).
enum VO2SimRouteKind: Sendable, Equatable {
    /// Segments 60–550 s long, grade drawn with an SD of 5–11 points.
    case hilly
    /// The same segments with an SD of 0.8 points.
    case flat
    /// One steady grade throughout.
    case constant(Double)

    var isHilly: Bool { self == .hilly }
}

/// One workout to simulate, with everything true about its day.
struct VO2SimWorkoutPlan: Sendable {
    var index: Int
    var id: String
    var day: Double
    var activity: VO2SimActivityKind
    var route: VO2SimRouteKind
    var isHard: Bool
    var hasStops: Bool
    var minutes: Double
    var seed: UInt64
    /// True on-foot VO2max on the day.
    var vo2max: Double
    /// Change in the true walking and running economy since day 0, log units.
    var economyShift: Double
    /// A fixed share of true reserve to hold, for steady walks.
    var steadyShare: Double?
    var coasting: Bool
    var heartRateEdit: VO2SimHeartRateEdit

    var onTrail: Bool { activity != .ride && route.isHilly }

    /// How the engine sees it: hilly walks are tagged hikes on trail, the
    /// rest road walks, so World A matches the model's surface rule.
    var engineActivity: VO2Activity {
        switch activity {
        case .walk: route.isHilly ? .hike : .walk
        case .run: .run
        case .ride: .ride
        }
    }

    var surfaceTag: VO2Surface? {
        activity == .ride ? nil : (onTrail ? .trail : .road)
    }
}

/// Per-second truth of one workout.
struct VO2SimMotion: Sendable {
    var grades: [Double]
    /// Horizontal speed, m/s; 0 while stopped. Empty for rides.
    var speeds: [Double]
    /// The gait of each second; a run walks the climbs it cannot run. Empty
    /// for rides.
    var gaits: [VO2Gait]
    /// True power, watts. Empty on foot.
    var power: [Double]
    var demands: [Double]

    var seconds: Int { demands.count }

    func isMoving(_ second: Int) -> Bool {
        speeds.isEmpty || speeds[second] >= VO2Units.standingSpeed
    }
}

/// Grade profiles: segments, then a 45 s moving average.
enum VO2SimRoute {
    static let smoothingSeconds = 45

    static func grades(_ kind: VO2SimRouteKind, seconds: Int, random: inout VO2SimRandom) -> [Double] {
        switch kind {
        case let .constant(grade): return Array(repeating: grade, count: seconds)
        case .flat: return segmented(seconds: seconds, sd: 0.8, random: &random)
        case .hilly: return segmented(seconds: seconds, sd: random.uniform(5 ... 11), random: &random)
        }
    }

    static func segmented(seconds: Int, sd: Double, random: inout VO2SimRandom) -> [Double] {
        var raw: [Double] = []
        while raw.count < seconds {
            let length = random.integer(60 ... 550)
            let grade = min(max(random.normal(mean: 0, sd: sd), -25), 25)
            raw += repeatElement(grade, count: length)
        }
        return movingAverage(Array(raw.prefix(seconds)), window: smoothingSeconds)
    }

    /// Centered moving average; the window shrinks at the ends.
    static func movingAverage(_ values: [Double], window: Int) -> [Double] {
        var prefix = [0.0]
        for value in values { prefix.append((prefix.last ?? 0) + value) }
        let half = window / 2
        return values.indices.map { index in
            let lower = max(0, index - half)
            let upper = min(values.count, index + half + 1)
            return (prefix[upper] - prefix[lower]) / Double(upper - lower)
        }
    }
}

/// Finds walking and running speeds that respect an effort limit.
struct VO2SimPacer: Sendable {
    let truth: VO2SimTruth
    let plan: VO2SimWorkoutPlan

    func demand(_ horizontal: Double, grade: Double, gait: VO2Gait) -> Double {
        let along = VO2CostModel.alongSlope(horizontalSpeed: horizontal, grade: grade)
        return VO2SimCost.footDemand(truth, gait: gait, speed: along, grade: grade, onTrail: plan.onTrail, economyShift: plan.economyShift)
    }

    /// The fastest speed in the range whose demand stays at or under the target.
    func speed(forDemand target: Double, grade: Double, gait: VO2Gait, range: ClosedRange<Double>) -> Double {
        if demand(range.upperBound, grade: grade, gait: gait) <= target { return range.upperBound }
        if demand(range.lowerBound, grade: grade, gait: gait) >= target { return range.lowerBound }
        var low = range.lowerBound
        var high = range.upperBound
        for _ in 0 ..< 30 {
            let middle = (low + high) / 2
            if demand(middle, grade: grade, gait: gait) > target { high = middle } else { low = middle }
        }
        return low
    }
}

/// Section 17.2's generator: grade, speed or power, second by second.
struct VO2SimMotionMaker: Sendable {
    let truth: VO2SimTruth
    let plan: VO2SimWorkoutPlan

    static let walkingRange: ClosedRange<Double> = 0.4 ... 1.85
    static let runningRange: ClosedRange<Double> = 1.5 ... 4.5
    static let coastPeriod = 180
    static let coastSeconds = 30

    func make(random: inout VO2SimRandom) -> VO2SimMotion {
        let seconds = Int(plan.minutes * 60)
        if plan.activity == .ride { return ride(seconds: seconds, random: &random) }
        let grades = VO2SimRoute.grades(plan.route, seconds: seconds, random: &random)
        return foot(grades: grades, random: &random)
    }

    private func foot(grades: [Double], random: inout VO2SimRandom) -> VO2SimMotion {
        let gait: VO2Gait = plan.activity == .run ? .run : .walk
        let pacer = VO2SimPacer(truth: truth, plan: plan)
        let base = gait == .run ? random.uniform(2.4 ... 3.4) : random.uniform(1.15 ... 1.55)
        let target = targetDemand(random: &random)
        var track = pacedTrack(grades, base: base, target: target, planned: gait, pacer: pacer)
        if plan.hasStops { addStops(&track.speeds, random: &random) }
        let demands = track.speeds.indices.map { pacer.demand(track.speeds[$0], grade: grades[$0], gait: track.gaits[$0]) }
        return VO2SimMotion(grades: grades, speeds: track.speeds, gaits: track.gaits, power: [], demands: demands)
    }

    /// Speed and gait for each second, chosen afresh at the start of each step.
    private func pacedTrack(_ grades: [Double], base: Double, target: Double, planned: VO2Gait, pacer: VO2SimPacer) -> (speeds: [Double], gaits: [VO2Gait]) {
        let stepSeconds = Int(VO2Units.stepSeconds)
        var speeds = Array(repeating: base, count: grades.count)
        var gaits = Array(repeating: planned, count: grades.count)
        for start in stride(from: 0, to: grades.count, by: stepSeconds) {
            let gait = gaitForStep(grades[start], target: target, planned: planned, pacer: pacer)
            let speed = pacedSpeed(grades[start], base: base, target: target, gait: gait, pacer: pacer)
            let seconds = start ..< min(start + stepSeconds, grades.count)
            speeds.replaceSubrange(seconds, with: repeatElement(speed, count: seconds.count))
            gaits.replaceSubrange(seconds, with: repeatElement(gait, count: seconds.count))
        }
        return (speeds, gaits)
    }

    /// A runner who cannot stay under the limit even at the slowest running
    /// speed here (1.5 m/s, this generator's choice) walks that stretch, as
    /// people changed to walking below a transition speed measured at each
    /// gradient tested (Minetti et al. 1994).
    func gaitForStep(_ grade: Double, target: Double, planned: VO2Gait, pacer: VO2SimPacer) -> VO2Gait {
        let tooSteepToRun = pacer.demand(Self.runningRange.lowerBound, grade: grade, gait: .run) > target
        return planned == .run && tooSteepToRun ? .walk : planned
    }

    /// Speed falls by exp(−0.035·|G + 2|) and then further until demand stays
    /// under the effort limit; a hard or steady walk goes as fast as its
    /// target allows.
    private func pacedSpeed(_ grade: Double, base: Double, target: Double, gait: VO2Gait, pacer: VO2SimPacer) -> Double {
        let range = gait == .run ? Self.runningRange : Self.walkingRange
        let cap = pacer.speed(forDemand: target, grade: grade, gait: gait, range: range)
        if plan.isHard || plan.steadyShare != nil { return cap }
        return max(range.lowerBound, min(base * exp(-0.035 * abs(grade + 2)), cap))
    }

    /// The person's effort limit, the same on foot whatever the gait, as
    /// section 17.2's generator states it.
    private func targetDemand(random: inout VO2SimRandom) -> Double {
        if let share = plan.steadyShare { return VO2Units.restingCost + share * (plan.vo2max - VO2Units.restingCost) }
        if plan.isHard { return random.uniform(0.80 ... 0.97) * plan.vo2max }
        return truth.effortLimit * plan.vo2max
    }

    private func addStops(_ speeds: inout [Double], random: inout VO2SimRandom) {
        guard speeds.count > 900 else { return }
        for _ in 0 ..< random.integer(1 ... 2) {
            let length = random.integer(20 ... 100)
            let start = random.integer(300 ... speeds.count - length - 1)
            for index in start ..< start + length { speeds[index] = 0 }
        }
    }

    private func ride(seconds: Int, random: inout VO2SimRandom) -> VO2SimMotion {
        let bike = plan.vo2max * exp(truth.bikeOffset)
        var wobble = VO2SimAR1(sd: 0.08, correlation: 0.9, random: &random)
        var power = Array(repeating: 0.0, count: seconds)
        var index = 0
        while index < seconds {
            let length = random.integer(60 ... 550)
            let share = plan.isHard ? random.uniform(0.80 ... 0.95) : random.uniform(0.45 ... 0.75)
            let watts = max(0, (share * bike - 7) * truth.weightKg / (10.8 * exp(truth.efficiency)))
            for second in index ..< min(seconds, index + length) {
                let noise = wobble.advance(&random)
                power[second] = isCoasting(second) ? 0 : max(0, watts * (1 + noise))
            }
            index += length
        }
        let demands = power.map { VO2SimCost.rideDemand(truth, power: $0) }
        return VO2SimMotion(grades: Array(repeating: 0, count: seconds), speeds: [], gaits: [], power: power, demands: demands)
    }

    private func isCoasting(_ second: Int) -> Bool {
        plan.coasting && second % Self.coastPeriod >= Self.coastPeriod - Self.coastSeconds
    }
}
