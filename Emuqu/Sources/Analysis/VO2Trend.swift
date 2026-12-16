import Foundation

/// What a trend window shows (section 12).
enum VO2TrendStatus: String, Codable, Sendable {
    case improving
    case declining
    case steady
    case noClearChange
    case notEnoughHistory
    case notEnoughRecentWorkouts
}

/// One window's reading: the status, the fitness change in mL/kg/min and the
/// part of the change that came only from body weight.
struct VO2TrendReading: Codable, Equatable, Sendable {
    var status: VO2TrendStatus
    var change: Double?
    var changeSD: Double?
    var weightPart: Double?
}

/// Section 12: fitness change against weekly snapshots, with weight-only
/// change taken out.
enum VO2Trend {
    static let windowDays = [84.0, 182.0]
    static let nearestSnapshotDays = 10.0
    static let modelDrift = 0.02
    static let threshold = 1.28
    static let steadyLimit = 3.5
    static let weightLineShare = 0.01

    /// The weekly check: updates the consecutive-week counts and returns one
    /// reading per window.
    static func weeklyCheck(_ state: VO2State, weekStart: Date, calendar: Calendar) -> (state: VO2State, readings: [VO2TrendReading]) {
        var copy = state
        guard hasRecentEvidence(state, weekStart: weekStart, calendar: calendar) else {
            copy.trendWindows = windowDays.map { _ in VO2TrendCounter() }
            return (copy, windowDays.map { _ in VO2TrendReading(status: .notEnoughRecentWorkouts) })
        }
        var readings: [VO2TrendReading] = []
        for (index, days) in windowDays.enumerated() {
            let reading = windowReading(state, counter: &copy.trendWindows[index], weekStart: weekStart, days: days)
            readings.append(reading)
        }
        return (copy, readings)
    }

    /// Each of the last two weeks holds at least one used workout or anchor.
    static func hasRecentEvidence(_ state: VO2State, weekStart: Date, calendar: Calendar) -> Bool {
        [-1, -2].allSatisfy { offset in
            calendar.date(byAdding: .weekOfYear, value: offset, to: weekStart).map { state.evidenceWeeks.contains($0) } ?? false
        }
    }

    static func nearestSnapshot(_ state: VO2State, to target: Date) -> VO2Snapshot? {
        let limit = nearestSnapshotDays * VO2State.secondsPerDay
        return state.snapshots
            .filter { abs($0.date.timeIntervalSince(target)) <= limit }
            .min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
    }

    private static func windowReading(_ state: VO2State, counter: inout VO2TrendCounter, weekStart: Date, days: Double) -> VO2TrendReading {
        let target = weekStart.addingTimeInterval(-days * VO2State.secondsPerDay)
        guard let snapshot = nearestSnapshot(state, to: target) else { return VO2TrendReading(status: .notEnoughHistory) }
        let comparison = VO2TrendComparison(state: state, snapshot: snapshot, miss: VO2Display.missFactor(state.missRatios))
        counter.weeksImproving = comparison.z > threshold ? counter.weeksImproving + 1 : 0
        counter.weeksDeclining = comparison.z < -threshold ? counter.weeksDeclining + 1 : 0
        return VO2TrendReading(status: status(counter, comparison), change: comparison.change, changeSD: comparison.changeSD, weightPart: comparison.weightPart)
    }

    private static func status(_ counter: VO2TrendCounter, _ comparison: VO2TrendComparison) -> VO2TrendStatus {
        if counter.weeksImproving >= 2 { return .improving }
        if counter.weeksDeclining >= 2 { return .declining }
        let reach = abs(comparison.change) + threshold * comparison.changeSD
        return reach <= steadyLimit ? .steady : .noClearChange
    }
}

extension VO2TrendReading {
    init(status: VO2TrendStatus) {
        self.init(status: status, change: nil, changeSD: nil, weightPart: nil)
    }
}

/// The arithmetic of section 12 for one snapshot.
struct VO2TrendComparison: Sendable {
    let z: Double
    let change: Double
    let changeSD: Double
    let weightPart: Double?

    init(state: VO2State, snapshot: VO2Snapshot, miss: Double) {
        let v = state.logVO2max
        let variance = state.logVO2maxVariance
        let cross = snapshot.crossCovariance.first ?? 0
        let weightChange = state.weightTotal - snapshot.weightTotal
        let delta = v - snapshot.mean - weightChange
        let deltaVariance = max(0, variance + snapshot.variance - 2 * cross) + VO2Trend.modelDrift * VO2Trend.modelDrift
        z = delta / (deltaVariance.squareRoot() * miss)
        let now = exp(v - weightChange)
        let then = exp(snapshot.mean)
        change = now - then
        let changeVariance = now * now * variance + then * then * snapshot.variance - 2 * now * then * cross + pow(VO2Trend.modelDrift * now, 2)
        changeSD = max(0, changeVariance).squareRoot() * miss
        let weightPart = exp(v) - now
        self.weightPart = abs(weightChange) > VO2Trend.weightLineShare ? weightPart : nil
    }
}
