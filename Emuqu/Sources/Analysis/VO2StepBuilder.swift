import Foundation

/// Section 4: turns a workout's raw sensor data into 5 s steps. The order is
/// fixed: check each fix, form the 5 s values, remove bad readings, speed jumps
/// and speeds that cannot be walking, smooth what is left, then calculate
/// grade and workload.
struct VO2StepBuilder: Sendable {
    let input: VO2WorkoutInput

    static let walkingSpeedLimit = 1.96
    static let maximumFootSpeed = 8.0
    static let worstHorizontalAccuracy = 20.0
    static let chipSmoothingHalfWidth = 5
    static let positionSmoothingHalfWidth = 12
    static let standingFlagSteps = 24

    func build() -> [VO2Step] {
        input.activity == .ride ? buildRide() : buildFoot()
    }

    var stepCount: Int { input.stepCount }

    func stepTime(_ index: Int) -> Double {
        Double(index) * VO2Units.stepSeconds
    }

    func stepIndex(_ time: Double) -> Int {
        Int((time / VO2Units.stepSeconds).rounded(.down))
    }

    /// True when the middle of the step lies in a pause.
    func pausedSteps() -> [Bool] {
        (0 ..< stepCount).map { index in
            let middle = stepTime(index) + VO2Units.stepSeconds / 2
            return input.pauses.contains { $0.contains(middle) }
        }
    }

    /// Mean of the timed values that fall in each step.
    func stepMeans(_ values: [VO2TimedValue]) -> [Double?] {
        var sums = Array(repeating: 0.0, count: stepCount)
        var counts = Array(repeating: 0, count: stepCount)
        for sample in values {
            let index = stepIndex(sample.time)
            guard index >= 0, index < stepCount else { continue }
            sums[index] += sample.value
            counts[index] += 1
        }
        return (0 ..< stepCount).map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : nil }
    }

    private func buildFoot() -> [VO2Step] {
        let paused = pausedSteps()
        let fixes = VO2FixTrack(fixes: input.fixes, maximumSpeed: Self.maximumFootSpeed, worstAccuracy: Self.worstHorizontalAccuracy)
        let cadence = stepMeans(input.cadence)
        let speeds = preparedSpeeds(track: fixes, paused: paused, cadence: cadence)
        let gaits = VO2GaitClassifier(activity: input.activity).classify(speeds: speeds.smoothed, cadence: cadence)
        let altitudes = stepMeans(input.altitudes.map { VO2TimedValue(time: $0.time, value: $0.meters) })
        let distances = fixes.stepDistances(stepCount: stepCount)
        let grades = VO2GradeEstimator(
            profile: input.profile, distances: distances, altitudes: altitudes, standing: speeds.standing, removed: speeds.removed,
            altitudeGradeSD: input.altitudeGradeSD
        ).grades()
        let raw = VO2RawFootSteps(paused: paused, speeds: speeds, gaits: gaits, grades: grades, cadence: cadence, altitudes: altitudes)
        return assembleFoot(raw)
    }

    private func buildRide() -> [VO2Step] {
        let paused = pausedSteps()
        let power = stepMeans(input.power)
        let altitudes = stepMeans(input.altitudes.map { VO2TimedValue(time: $0.time, value: $0.meters) })
        let measured: [VO2MeasuredWorkload] = (0 ..< stepCount).map { index in
            if paused[index] { return .paused }
            guard let watts = power[index] else { return .missing }
            return .measured(.ride(power: max(watts, 0)), doubtful: false)
        }
        let filled = VO2GapFiller(measured: measured).fill()
        let moving = Self.cumulativeMoving(paused.map { !$0 })
        return (0 ..< stepCount).map { index in
            rideStep(index, filled: filled[index], power: power[index], altitude: altitudes[index], paused: paused, moving: moving[index])
        }
    }

    private func rideStep(_ index: Int, filled: VO2FilledWorkload, power: Double?, altitude: Double?, paused: [Bool], moving: Double) -> VO2Step {
        VO2Step(
            time: stepTime(index), workload: filled.workload, horizontalSpeed: nil, grade: 0, gradeSD: 0, gait: nil,
            cadence: nil, power: power, altitude: altitude, isFilled: filled.isFilled, isDoubtful: filled.isDoubtful,
            isStanding: paused[index], isPaused: paused[index], restartsLag: filled.restartsLag,
            movingSeconds: moving, blockFlag: filled.isDoubtful
        )
    }
}

/// The per-step pieces of a foot workout before they are assembled.
struct VO2RawFootSteps: Sendable {
    let paused: [Bool]
    let speeds: VO2PreparedSpeeds
    let gaits: [VO2GaitDecision]
    let grades: [VO2GradeState]
    let cadence: [Double?]
    let altitudes: [Double?]
}

/// A step's workload before gaps are filled.
enum VO2MeasuredWorkload: Equatable, Sendable {
    case measured(VO2Workload, doubtful: Bool)
    case paused
    case missing
    /// A reading that cannot be right (section 4.6): treated as missing and
    /// always doubtful, however short the gap.
    case falseReading

    var isGap: Bool { self == .missing || self == .falseReading }
}

/// A step's workload after the gap rules of section 4.6.
struct VO2FilledWorkload: Equatable, Sendable {
    var workload: VO2Workload
    var isFilled: Bool
    var isDoubtful: Bool
    var restartsLag: Bool
}
