import Foundation

/// Section 14: an outdoor value from the Ebbeling equation over 4 minutes of
/// steady walking at 4–6 percent grade, 0.9–2.0 m/s and 50–70 percent of M.
/// Logged and never blended in.
enum VO2ConsistencyCheck {
    static let windowSteps = 48
    static let gradeRange = 4.0 ... 6.0
    static let speedRange = 0.9 ... 2.0
    static let heartRateShare = 0.5 ... 0.7
    static let metersPerSecondToMph = 2.236_936
    static let minimumResults = 5
    static let disagreement = 10.0

    /// 15.1 + 21.8·mph − 0.327·HR − 0.263·mph·age + 0.00504·HR·age + 5.98·sex, sex 1 for men.
    static func ebbeling(mph: Double, heartRate: Double, age: Int, isFemale: Bool) -> Double {
        let years = Double(age)
        return 15.1 + 21.8 * mph - 0.327 * heartRate - 0.263 * mph * years + 0.00504 * heartRate * years + (isFemale ? 0 : 5.98)
    }

    /// The first qualifying 4-minute stretch's value, or nil.
    static func value(steps: [VO2Step], readings: [VO2HeartRateReading], maxHeartRate: Double, age: Int, isFemale: Bool) -> Double? {
        let rates = stepHeartRates(readings, stepCount: steps.count)
        let qualifies = steps.indices.map { isSteadyWalk(steps[$0], heartRate: rates[$0], maxHeartRate: maxHeartRate) }
        guard let start = firstRun(qualifies, length: windowSteps) else { return nil }
        let window = start ..< start + windowSteps
        let speed = window.compactMap { steps[$0].horizontalSpeed }.reduce(0, +) / Double(windowSteps)
        let heartRate = window.compactMap { rates[$0] }.reduce(0, +) / Double(windowSteps)
        return ebbeling(mph: speed * metersPerSecondToMph, heartRate: heartRate, age: age, isFemale: isFemale)
    }

    private static func isSteadyWalk(_ step: VO2Step, heartRate: Double?, maxHeartRate: Double) -> Bool {
        guard let speed = step.horizontalSpeed, let heartRate, step.gait == .walk, !step.isDoubtful, !step.isFilled, !step.isStanding else { return false }
        return gradeRange.contains(step.grade) && speedRange.contains(speed) && heartRateShare.contains(heartRate / maxHeartRate)
    }

    static func stepHeartRates(_ readings: [VO2HeartRateReading], stepCount: Int) -> [Double?] {
        let grouped = Dictionary(grouping: readings) { Int(($0.midpoint / VO2Units.stepSeconds).rounded(.down)) }
        return (0 ..< stepCount).map { index in
            grouped[index].map { $0.map(\.bpm).reduce(0, +) / Double($0.count) }
        }
    }

    static func firstRun(_ flags: [Bool], length: Int) -> Int? {
        var run = 0
        for (index, flag) in flags.enumerated() {
            run = flag ? run + 1 : 0
            if run == length { return index - length + 1 }
        }
        return nil
    }

    /// The detail view says the methods disagree when the median difference
    /// over five or more results exceeds 10 mL/kg/min.
    static func disagrees(_ differences: [Double]) -> Bool {
        differences.count >= minimumResults && abs(VO2Statistics.median(differences)) > disagreement
    }
}
