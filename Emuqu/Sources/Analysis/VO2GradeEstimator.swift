import Foundation

/// Section 4.3: grade from a least-squares line of altitude against horizontal
/// distance in a window centred on the current position. Windows never cross
/// a removed stretch of track.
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
        guard let line = fittedLine(at: index, here: here), coveredRecently(index, here: here) else {
            return last.map { .held(grade: $0.grade, sd: $0.sd) } ?? .beforeFirstDistance
        }
        let grade = line.slope * 100
        if abs(grade) > Self.largestGrade { return .outOfRange }
        let sd = (profile.gradeFloor * profile.gradeFloor + pow(line.slopeSE * 100, 2) + altitudeGradeSD * altitudeGradeSD).squareRoot()
        return .measured(grade: grade, sd: sd)
    }

    /// At least 10 m covered in the last 60 s, unless the person is standing,
    /// when grade does not matter.
    private func coveredRecently(_ index: Int, here: VO2StepDistance) -> Bool {
        if standing[index] { return true }
        let window = max(0, index - Self.recentSteps) ..< index
        guard let before = window.lazy.compactMap({ self.distances[$0] }).first(where: { $0.segment == here.segment }) else { return false }
        return here.meters - before.meters >= Self.minimumRecentDistance
    }

    private func fittedLine(at index: Int, here: VO2StepDistance) -> VO2Line? {
        let half = profile.gradeWindowMeters / 2
        let points = windowPoints(from: index, step: -1, here: here, half: half)
            + windowPoints(from: index + 1, step: 1, here: here, half: half)
        let xs = points.map(\.x)
        guard let low = xs.min(), let high = xs.max(), high - low >= Self.minimumSpan else { return nil }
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
