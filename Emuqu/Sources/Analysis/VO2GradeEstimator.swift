import Foundation

/// Section 4.3: grade from a least-squares line of altitude against horizontal
/// distance in a window centred on the current position. Windows never cross
/// a removed stretch of track. When a window's grade is less certain than
/// `doubtfulSD`, wider windows are tried (`wideningFactors`) and the first
/// certain one gives the grade: a height error divided over a longer distance
/// is a smaller grade error. A wider window gives the average grade over its
/// length, so a short rise or dip inside it counts at that average.
struct VO2GradeEstimator: Sendable {
    let profile: VO2RecordingProfile
    let distances: [VO2StepDistance?]
    let altitudes: [Double?]
    let standing: [Bool]
    /// Steps removed as speed jumps or speeds that cannot be walking; a grade
    /// window never reaches across one (section 4.6).
    let removed: [Bool]
    /// The whole workout's altitude uncertainty, percent grade (section 18.3).
    var altitudeGradeSD = 0.0

    static let minimumSpan = 25.0
    static let minimumRecentDistance = 10.0
    static let recentSteps = 12
    static let doubtfulSD = 1.5
    static let largestGrade = 40.0
    static let scanLimit = 720
    /// Multiples of the profile's window tried in turn, up to 400 m native and
    /// 480 m imported. A choice of this design, not a published value: each
    /// doubling halves the grade error a fixed height error makes. A first
    /// version, tried on one person's 406 workouts, took the used count from
    /// 196 to 290 and moved the workouts already used by an absolute median
    /// of 0.14 mL/kg/min.
    static let wideningFactors: [Double] = [1, 2, 4, 8]

    func grades() -> [VO2GradeState] {
        var result: [VO2GradeState] = []
        var last: (grade: Double, sd: Double)?
        for index in distances.indices {
            let state = grade(at: index, last: last)
            if case let .measured(grade, sd) = state { last = (grade, sd) }
            result.append(state)
        }
        return result
    }

    private func grade(at index: Int, last: (grade: Double, sd: Double)?) -> VO2GradeState {
        guard let here = distances[index] else { return .missing }
        if here.meters < Self.minimumSpan { return .beforeFirstDistance }
        guard coveredRecently(index, here: here), let fit = widenedFit(at: index, here: here) else {
            return last.map { .held(grade: $0.grade, sd: $0.sd) } ?? .beforeFirstDistance
        }
        if abs(fit.grade) > Self.largestGrade { return .outOfRange }
        return .measured(grade: fit.grade, sd: fit.sd)
    }

    /// The grade from the narrowest window whose SD is at most `doubtfulSD`.
    /// When none is, the least uncertain window's grade, which stays flagged.
    /// The `largestGrade` limit applies to the grade chosen here.
    /// Nil when the profile's own window has no line, as before any widening.
    /// A wider window counts only when it reaches at least the narrower
    /// window's half on both sides, so a gap or the end of the track never
    /// gives a step the grade of ground far to one side. Nothing widens when
    /// the floor and the workout's altitude SD together are above
    /// `doubtfulSD`, since no width could pass.
    private func widenedFit(at index: Int, here: VO2StepDistance) -> (grade: Double, sd: Double)? {
        let fixedVariance = profile.gradeFloor * profile.gradeFloor + altitudeGradeSD * altitudeGradeSD
        guard let narrow = fit(at: index, here: here, factor: 1, fixedVariance: fixedVariance) else { return nil }
        if narrow.sd <= Self.doubtfulSD || fixedVariance > Self.doubtfulSD * Self.doubtfulSD { return narrow }
        var leastUncertain = narrow
        for factor in Self.wideningFactors.dropFirst() {
            guard let wider = fit(at: index, here: here, factor: factor, fixedVariance: fixedVariance) else { continue }
            if wider.sd <= Self.doubtfulSD { return wider }
            if wider.sd < leastUncertain.sd { leastUncertain = wider }
        }
        return leastUncertain
    }

    /// The grade and its SD from `factor` times the profile's window. A wider
    /// window must reach the narrower window's half on both sides.
    private func fit(at index: Int, here: VO2StepDistance, factor: Double, fixedVariance: Double) -> (grade: Double, sd: Double)? {
        let half = profile.gradeWindowMeters / 2 * factor
        guard let line = fittedLine(at: index, here: here, half: half, reachingBothSides: factor > 1 ? half / 2 : nil) else { return nil }
        return (line.slope * 100, (fixedVariance + pow(line.slopeSE * 100, 2)).squareRoot())
    }

    /// At least 10 m covered in the last 60 s, unless the person is standing,
    /// when grade does not matter.
    private func coveredRecently(_ index: Int, here: VO2StepDistance) -> Bool {
        if standing[index] { return true }
        let window = max(0, index - Self.recentSteps) ..< index
        guard let before = window.lazy.compactMap({ self.distances[$0] }).first(where: { $0.segment == here.segment }) else { return false }
        return here.meters - before.meters >= Self.minimumRecentDistance
    }

    /// The line through the window, or nil when it spans under 25 m, or when
    /// `reachingBothSides` is given and the points do not reach that far
    /// behind and ahead of the step.
    private func fittedLine(at index: Int, here: VO2StepDistance, half: Double, reachingBothSides reach: Double?) -> VO2Line? {
        let points = windowPoints(from: index, step: -1, here: here, half: half)
            + windowPoints(from: index + 1, step: 1, here: here, half: half)
        let xs = points.map(\.x)
        guard let low = xs.min(), let high = xs.max(), high - low >= Self.minimumSpan else { return nil }
        if let reach, here.meters - low < reach || high - here.meters < reach { return nil }
        return VO2Line.fit(points)
    }

    /// Points walking away from the step in one direction until the window,
    /// the segment or the scan limit ends. Steps with no distance are skipped.
    private func windowPoints(from start: Int, step: Int, here: VO2StepDistance, half: Double) -> [(x: Double, y: Double)] {
        var points: [(x: Double, y: Double)] = []
        var index = start
        while index >= 0, index < distances.count, abs(index - start) <= Self.scanLimit, !removed[index] {
            if let distance = distances[index], distance.segment != here.segment || abs(distance.meters - here.meters) > half { break }
            if let point = windowPoint(index, here: here, half: half) { points.append(point) }
            index += step
        }
        return points
    }

    private func windowPoint(_ index: Int, here: VO2StepDistance, half: Double) -> (x: Double, y: Double)? {
        guard let distance = distances[index], distance.segment == here.segment,
              abs(distance.meters - here.meters) <= half, let altitude = altitudes[index] else { return nil }
        return (distance.meters, altitude)
    }
}

/// A least-squares line with the standard error of its slope.
struct VO2Line: Equatable, Sendable {
    var slope: Double
    var slopeSE: Double

    static func fit(_ points: [(x: Double, y: Double)]) -> VO2Line? {
        guard points.count >= 3 else { return nil }
        let count = Double(points.count)
        let meanX = points.reduce(0) { $0 + $1.x } / count
        let meanY = points.reduce(0) { $0 + $1.y } / count
        let sxx = points.reduce(0) { $0 + ($1.x - meanX) * ($1.x - meanX) }
        guard sxx > 0 else { return nil }
        let slope = points.reduce(0) { $0 + ($1.x - meanX) * ($1.y - meanY) } / sxx
        let residuals = points.reduce(0) { $0 + pow($1.y - meanY - slope * ($1.x - meanX), 2) }
        return VO2Line(slope: slope, slopeSE: (residuals / (count - 2) / sxx).squareRoot())
    }
}
