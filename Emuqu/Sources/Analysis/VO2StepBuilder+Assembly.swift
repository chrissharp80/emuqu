import Foundation

extension VO2StepBuilder {
    /// Puts each foot step together: pauses and standing are real workload,
    /// false readings are treated as missing, and gaps follow section 4.6.
    func assembleFoot(_ raw: VO2RawFootSteps) -> [VO2Step] {
        let measured = (0 ..< stepCount).map { measuredFoot(raw, $0) }
        let filled = VO2GapFiller(measured: measured).fill()
        let moving = Self.cumulativeMoving((0 ..< stepCount).map { !raw.paused[$0] && !raw.speeds.standing[$0] })
        let standingRuns = Self.standingRunLengths(raw.speeds.standing)
        return (0 ..< stepCount).map { index in
            footStep(raw, index, filled: filled[index], moving: moving[index], standingRun: standingRuns[index])
        }
    }

    private func measuredFoot(_ raw: VO2RawFootSteps, _ index: Int) -> VO2MeasuredWorkload {
        if raw.paused[index] { return .paused }
        if raw.speeds.standing[index] { return .measured(.standing, doubtful: false) }
        guard let horizontal = raw.speeds.smoothed[index] else { return .missing }
        if isImpossibleWalking(raw, index, horizontal) { return .falseReading }
        switch raw.grades[index] {
        case let .measured(grade, sd):
            let speed = VO2CostModel.alongSlope(horizontalSpeed: horizontal, grade: grade)
            let doubtful = raw.gaits[index].isDoubtful || sd > VO2GradeEstimator.doubtfulSD
            return .measured(.foot(speed: speed, grade: grade, gait: raw.gaits[index].gait), doubtful: doubtful)
        case let .held(grade, _):
            let speed = VO2CostModel.alongSlope(horizontalSpeed: horizontal, grade: grade)
            return .measured(.foot(speed: speed, grade: grade, gait: raw.gaits[index].gait), doubtful: raw.gaits[index].isDoubtful)
        case .beforeFirstDistance:
            return .measured(.foot(speed: horizontal, grade: 0, gait: raw.gaits[index].gait), doubtful: true)
        case .outOfRange:
            return .falseReading
        case .missing:
            return .missing
        }
    }

    /// A walk or hike faster than 1.96 m/s that does not count as running.
    private func isImpossibleWalking(_ raw: VO2RawFootSteps, _ index: Int, _ horizontal: Double) -> Bool {
        input.activity.isWalkOrHike && horizontal > Self.walkingSpeedLimit && raw.gaits[index].gait != .run
    }

    private func footStep(_ raw: VO2RawFootSteps, _ index: Int, filled: VO2FilledWorkload, moving: Double, standingRun: Int) -> VO2Step {
        let grade = Self.gradeValue(raw.grades[index], held: filled.workload)
        let walkingTooFast = raw.gaits[index].gait == .walk && (raw.speeds.smoothed[index] ?? 0) > Self.walkingSpeedLimit
        let flag = filled.isDoubtful || raw.speeds.removed[index] || grade.value < -5 || walkingTooFast || standingRun > Self.standingFlagSteps
        return VO2Step(
            time: stepTime(index), workload: filled.workload, horizontalSpeed: raw.speeds.smoothed[index],
            grade: grade.value, gradeSD: grade.sd, gait: raw.gaits[index].gait, cadence: raw.cadence[index], power: nil,
            altitude: raw.altitudes[index], isFilled: filled.isFilled || isHeldGrade(raw, index),
            isDoubtful: filled.isDoubtful || raw.speeds.removed[index], isStanding: raw.speeds.standing[index] || raw.paused[index],
            isPaused: raw.paused[index], restartsLag: filled.restartsLag, movingSeconds: moving, blockFlag: flag
        )
    }

    /// A held grade counts as filled in, except while standing, when demand is
    /// the standing cost whatever the grade.
    private func isHeldGrade(_ raw: VO2RawFootSteps, _ index: Int) -> Bool {
        guard case .held = raw.grades[index] else { return false }
        return !raw.speeds.standing[index] && !raw.paused[index]
    }

    static func gradeValue(_ state: VO2GradeState, held workload: VO2Workload) -> (value: Double, sd: Double) {
        switch state {
        case let .measured(grade, sd), let .held(grade, sd): return (grade, sd)
        case .beforeFirstDistance: return (0, 0)
        case .outOfRange, .missing:
            if case let .foot(_, grade, _) = workload { return (grade, 0) }
            return (0, 0)
        }
    }

    /// Moving seconds before each step.
    static func cumulativeMoving(_ isMoving: [Bool]) -> [Double] {
        var result: [Double] = []
        var total = 0.0
        for moving in isMoving {
            result.append(total)
            total += moving ? VO2Units.stepSeconds : 0
        }
        return result
    }

    /// How many steps the current standing run has lasted, at each step.
    static func standingRunLengths(_ standing: [Bool]) -> [Int] {
        var run = 0
        return standing.map { isStanding in
            run = isStanding ? run + 1 : 0
            return run
        }
    }
}
