import Foundation

/// Which label the number carries (section 13).
enum VO2DisplayStage: Codable, Equatable, Sendable {
    /// Before the first usable workout or anchor: the body-data estimate.
    case startingEstimate
    /// Until a used workout in each of two weeks in a row, with no lab test.
    case learning
    case estimated
    case anchoredByLabTest(Date)
    case anchoredByRampTest(Date)
    /// A heart-rate-limiting medication is being taken: no number is shown.
    case hiddenForMedication
}

/// What the person sees: the median, its range and the label.
struct VO2DisplayValue: Codable, Equatable, Sendable {
    var vo2max: Double
    var lower: Double
    var upper: Double
    var logSD: Double
    var stage: VO2DisplayStage
}

/// Section 13: the shown range, the floor, and the scale factor that widens
/// it when the app does worse than it expected.
enum VO2Display {
    static let modelSpread = 0.05
    static let floorWithoutLabTest = 0.10
    static let minimumMissHistory = 10
    static let largestMiss = 2.0

    /// miss = min(max(1, √Q), 2) once ten used workouts exist, Q the average
    /// of d̄²/E over the last ten; 1 before that.
    static func missFactor(_ ratios: [Double]) -> Double {
        guard ratios.count >= minimumMissHistory else { return 1 }
        let average = ratios.suffix(minimumMissHistory).reduce(0, +) / Double(minimumMissHistory)
        return min(max(1, average.squareRoot()), largestMiss)
    }

    /// The number carried forward to `day`, as shown.
    static func value(_ state: VO2State, on day: Date, calendar: Calendar, onMedication: Bool) -> VO2DisplayValue {
        let current = state.advanced(to: day)
        let floor = current.anchors.latestLabTest == nil ? floorWithoutLabTest : 0
        let spread = max((current.logVO2maxVariance + modelSpread * modelSpread).squareRoot(), floor) * missFactor(current.missRatios)
        let median = current.logVO2max
        return VO2DisplayValue(
            vo2max: exp(median), lower: exp(median - spread), upper: exp(median + spread), logSD: spread,
            stage: onMedication ? .hiddenForMedication : stage(current, calendar: calendar)
        )
    }

    static func stage(_ state: VO2State, calendar: Calendar) -> VO2DisplayStage {
        if let lab = state.anchors.latestLabTest { return .anchoredByLabTest(lab) }
        if !state.hasEvidence { return .startingEstimate }
        if !hasTwoWeeksInARow(state.evidenceWeeks, calendar: calendar) { return .learning }
        if let ramp = state.anchors.latestRampTest { return .anchoredByRampTest(ramp) }
        return .estimated
    }

    static func hasTwoWeeksInARow(_ weeks: Set<Date>, calendar: Calendar) -> Bool {
        weeks.contains { week in
            calendar.date(byAdding: .weekOfYear, value: 1, to: week).map { weeks.contains($0) } ?? false
        }
    }
}
