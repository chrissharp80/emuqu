@testable import Emuqu
import Foundation

/// The quantities the section 17.2 tables state, computed over a population.
enum VO2SimMetrics {
    /// People whose history built.
    static func built(_ results: [VO2SimPersonResult]) -> [VO2SimPersonResult] {
        results.filter { $0.problem == nil && $0.finalEstimate.isFinite }
    }

    /// Root-mean-square of final estimate minus final truth, mL/kg/min.
    static func rmse(_ results: [VO2SimPersonResult]) -> Double {
        rootMeanSquare(built(results).map(\.error))
    }

    static func meanError(_ results: [VO2SimPersonResult]) -> Double {
        mean(built(results).map(\.error))
    }

    /// Share of people whose truth lies within ±k·σ_shown of the estimate.
    static func coverage(_ results: [VO2SimPersonResult], sigmas: Double) -> Double {
        let people = built(results)
        guard !people.isEmpty else { return 0 }
        let inside = people.filter { abs($0.logError) <= sigmas * $0.shownLogSD }.count
        return Double(inside) / Double(people.count)
    }

    /// Per person: mean error after used hilly workouts minus mean error after
    /// used flat ones. Hilly and flat walks are interleaved at random, so the
    /// slowly changing part of the error cancels and what is left is how much
    /// more a hilly workout pulls the number than a flat one.
    static func hillyMinusFlat(_ result: VO2SimPersonResult) -> Double? {
        let used = result.records.filter { $0.isUsed && $0.activity == .walk }
        let hilly = used.filter { $0.route.isHilly }.map(\.error)
        let flat = used.filter { !$0.route.isHilly }.map(\.error)
        guard !hilly.isEmpty, !flat.isEmpty else { return nil }
        return mean(hilly) - mean(flat)
    }

    static func hillyMinusFlat(_ results: [VO2SimPersonResult]) -> (average: Double, spread: Double, people: Int) {
        let values = built(results).compactMap { hillyMinusFlat($0) }
        return (mean(values), VO2Statistics.standardDeviation(values), values.count)
    }

    /// Per person: the estimated change over the last 90 days minus the true change.
    static func changeError(_ result: VO2SimPersonResult, days: Double = 90) -> Double? {
        guard let last = result.records.last else { return nil }
        let cut = last.day - days
        guard let earlier = result.records.last(where: { $0.day <= cut }) else { return nil }
        return (last.estimate - earlier.estimate) - (last.truth - earlier.truth)
    }

    static func changeRMSE(_ results: [VO2SimPersonResult], days: Double = 90) -> Double {
        rootMeanSquare(built(results).compactMap { changeError($0, days: days) })
    }

    /// Solver failures as a share of workouts that reached the solve.
    static func solverFailureShare(_ results: [VO2SimPersonResult]) -> (failures: Int, solved: Int) {
        let records = built(results).flatMap(\.records)
        let solved = records.filter { [.used, .doesNotMatch, .solverFailure].contains($0.outcome) }
        return (solved.filter { $0.outcome == .solverFailure }.count, solved.count)
    }

    /// Per person: mean error after used workouts of one activity minus another.
    static func activitySwing(_ result: VO2SimPersonResult, _ first: VO2SimActivityKind, _ second: VO2SimActivityKind) -> Double? {
        let used = result.records.filter(\.isUsed)
        let lhs = used.filter { $0.activity == first }.map(\.error)
        let rhs = used.filter { $0.activity == second }.map(\.error)
        guard !lhs.isEmpty, !rhs.isEmpty else { return nil }
        return mean(lhs) - mean(rhs)
    }

    /// Final estimates of the same people under two scenarios, second minus first.
    static func shifts(_ clean: [VO2SimPersonResult], _ changed: [VO2SimPersonResult]) -> [Double] {
        zip(clean, changed).compactMap { lhs, rhs in
            guard lhs.problem == nil, rhs.problem == nil, lhs.finalEstimate.isFinite, rhs.finalEstimate.isFinite else { return nil }
            return rhs.finalEstimate - lhs.finalEstimate
        }
    }

    /// The fitness change shown at the checkpoint nearest a day, against the
    /// earliest snapshot it still holds, as a share of that snapshot's value.
    static func shownChange(_ result: VO2SimPersonResult, atDay day: Double) -> Double? {
        guard let checkpoint = checkpoint(result, nearDay: day), let first = checkpoint.state.snapshots.first else { return nil }
        let comparison = VO2TrendComparison(state: checkpoint.state, snapshot: first, miss: VO2Display.missFactor(checkpoint.state.missRatios))
        return comparison.change / exp(first.mean)
    }

    static func checkpoint(_ result: VO2SimPersonResult, nearDay day: Double) -> VO2Checkpoint? {
        let target = VO2SimClock.date(day: day)
        return result.checkpoints.min { abs($0.weekStart.timeIntervalSince(target)) < abs($1.weekStart.timeIntervalSince(target)) }
    }

    static func mean(_ values: [Double]) -> Double {
        VO2Statistics.mean(values) ?? .nan
    }

    static func rootMeanSquare(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        return (values.reduce(0) { $0 + $1 * $1 } / Double(values.count)).squareRoot()
    }

    /// One line per table row, so the dedicated CI step's log holds the numbers.
    static func report(_ row: String, _ value: Double, limit: String) {
        print("VO2 simulation | \(row) | \(String(format: "%.2f", value)) | limit \(limit)")
    }
}
