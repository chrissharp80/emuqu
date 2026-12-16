import Foundation

/// Section 4.6: missing workload is never read as zero.
///
/// - up to 10 s: the last valid value, counted as filled in;
/// - over 10 s, up to 3 min: the last valid demand, filled in and doubtful
///   for the whole gap, since the full recording says how long it lasted;
/// - a recording that starts with data missing: the lag start, doubtful until
///   the first real reading;
/// - over 3 min: the lag restarts when data return, and the first 3 minutes
///   after that are doubtful.
struct VO2GapFiller: Sendable {
    let measured: [VO2MeasuredWorkload]

    static let shortGapSteps = 2
    static let longGapSteps = 36

    func fill() -> [VO2FilledWorkload] {
        let gaps = gapLengths()
        var result: [VO2FilledWorkload] = []
        var lastValid: VO2Workload?
        var doubtfulUntil = -1
        for index in measured.indices {
            let filled = step(index, lastValid: lastValid, gapLength: gaps[index], doubtfulUntil: &doubtfulUntil)
            lastValid = Self.lastValid(after: measured[index], previous: lastValid)
            result.append(filled)
        }
        return result
    }

    /// A pause is standing still, so a gap after it carries standing, not the
    /// movement before the pause.
    static func lastValid(after step: VO2MeasuredWorkload, previous: VO2Workload?) -> VO2Workload? {
        switch step {
        case let .measured(workload, _): workload
        case .paused: .standing
        case .missing, .falseReading: previous
        }
    }

    /// For a missing step, the length of the whole gap it belongs to; for the
    /// step right after a gap, the length of that gap; 0 otherwise.
    func gapLengths() -> [Int] {
        var lengths = Array(repeating: 0, count: measured.count)
        var start = 0
        while start < measured.count {
            guard measured[start].isGap else { start += 1; continue }
            var end = start
            while end + 1 < measured.count, measured[end + 1].isGap { end += 1 }
            for index in start ... end { lengths[index] = end - start + 1 }
            if end + 1 < measured.count { lengths[end + 1] = end - start + 1 }
            start = end + 1
        }
        return lengths
    }

    private func step(_ index: Int, lastValid: VO2Workload?, gapLength: Int, doubtfulUntil: inout Int) -> VO2FilledWorkload {
        switch measured[index] {
        case .paused:
            return VO2FilledWorkload(workload: .standing, isFilled: false, isDoubtful: true, restartsLag: gapLength > Self.longGapSteps)
        case let .measured(workload, doubtful):
            let restarts = gapLength > Self.longGapSteps
            if restarts { doubtfulUntil = index + Self.longGapSteps }
            let isDoubtful = doubtful || index < doubtfulUntil
            return VO2FilledWorkload(workload: workload, isFilled: false, isDoubtful: isDoubtful, restartsLag: restarts)
        case .missing:
            return missing(lastValid: lastValid, gapLength: gapLength)
        case .falseReading:
            var filled = missing(lastValid: lastValid, gapLength: gapLength)
            filled.isDoubtful = true
            return filled
        }
    }

    private func missing(lastValid: VO2Workload?, gapLength: Int) -> VO2FilledWorkload {
        guard let lastValid else {
            return VO2FilledWorkload(workload: .lagStart, isFilled: true, isDoubtful: true, restartsLag: false)
        }
        let isDoubtful = gapLength > Self.shortGapSteps
        return VO2FilledWorkload(workload: lastValid, isFilled: true, isDoubtful: isDoubtful, restartsLag: false)
    }
}
