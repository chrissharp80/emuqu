@testable import Emuqu
import Foundation

/// Section 17.3: the owner's report on real history. Not part of the app and
/// never run on a user's phone. Workouts are processed in date order up to a
/// cut-off, the state and everything the person had set are frozen, and
/// every later workout is predicted with the per-workout terms at their
/// starting means.
struct VO2RealHikeReport {
    let person: VO2Person
    let anchors: [VO2Anchor]
    let inputs: [VO2WorkoutInput]
    let cutoff: Date
    let calendar: Calendar

    static let hillyClimbPerKm = 25.0
    static let minimumPerGroup = 20
    static let comparisonClimb = 40.0
    static let limitBpm = 4.0
    static let z90 = 1.645
    static let minimumBandBlocks = 10

    enum Verdict: Equatable, CustomStringConvertible {
        case pass(String)
        case miss(String)
        case notEnoughData(String)

        var description: String {
            switch self {
            case let .pass(detail): "pass — \(detail)"
            case let .miss(detail): "missed target — \(detail)"
            case let .notEnoughData(detail): "not enough data — \(detail)"
            }
        }
    }

    struct ActivityReport: Equatable {
        var activity: String
        var hillyVersusFlat: Verdict?
        var climbsVersusFlats: Verdict?
        var versusPlainModel: Verdict
    }

    /// One later workout's misses at the frozen state.
    struct WorkoutMisses {
        var climbPerKm: Double
        var misses: [Double]
        var grades: [Double]
        var plainMisses: [Double]
    }

    func run() -> [ActivityReport] {
        let byID = Dictionary(inputs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let history = VO2History(person: person, workouts: inputs.map(\.summary), anchors: anchors, waitingWorkoutIDs: [])
        let engine = VO2Engine(history: history, calendar: calendar) { byID[$0] }
        guard case let .success(frozen) = engine.build(until: cutoff) else { return [] }
        let plainVO2max = plainVO2max(frozen)
        let later = inputs.filter { $0.start > cutoff && !person.isExcludedByMedication($0.start) }
        let groups: [(String, [VO2Activity])] = [("walking and hiking", [.walk, .hike]), ("running", [.run, .trailRun]), ("cycling", [.ride])]
        return groups.map { name, activities in
            let misses = later.filter { activities.contains($0.activity) }.compactMap { workoutMisses($0, state: frozen.state, plainVO2max: plainVO2max) }
            return report(name, misses: misses, isRide: activities == [.ride])
        }
    }

    private func report(_ name: String, misses: [WorkoutMisses], isRide: Bool) -> ActivityReport {
        ActivityReport(
            activity: name,
            hillyVersusFlat: isRide ? nil : hillyVersusFlat(misses),
            climbsVersusFlats: isRide ? nil : climbsVersusFlats(misses),
            versusPlainModel: versusPlain(misses)
        )
    }

    // MARK: Tests

    /// Test 1: regress each workout's average miss on climb per km; the 90
    /// percent interval for the difference between 0 and 40 m/km lies inside ±4 bpm.
    func hillyVersusFlat(_ misses: [WorkoutMisses]) -> Verdict {
        let hilly = misses.filter { $0.climbPerKm > Self.hillyClimbPerKm }.count
        let flat = misses.count - hilly
        guard hilly >= Self.minimumPerGroup, flat >= Self.minimumPerGroup else {
            return .notEnoughData("\(hilly) hilly and \(flat) flatter workouts; 20 of each are needed")
        }
        let fit = Self.regression(x: misses.map(\.climbPerKm), y: misses.map { VO2Statistics.mean($0.misses) ?? 0 })
        let difference = fit.slope * Self.comparisonClimb
        let half = Self.z90 * fit.slopeSE * Self.comparisonClimb
        return Self.verdict(center: difference, half: half, label: "40 m/km minus flat")
    }

    /// Test 2: uphill blocks minus flat blocks inside each workout.
    func climbsVersusFlats(_ misses: [WorkoutMisses]) -> Verdict {
        let differences = misses.compactMap(Self.uphillMinusFlat)
        guard differences.count >= Self.minimumPerGroup else {
            return .notEnoughData("\(differences.count) workouts with both kinds of blocks; 20 are needed")
        }
        let mean = VO2Statistics.mean(differences) ?? 0
        let half = Self.z90 * VO2Statistics.standardDeviation(differences) / Double(differences.count).squareRoot()
        return Self.verdict(center: mean, half: half, label: "uphill minus flat blocks")
    }

    static func uphillMinusFlat(_ workout: WorkoutMisses) -> Double? {
        let flat = workout.grades.indices.filter { (-2.0 ... 2.0).contains(workout.grades[$0]) }.map { workout.misses[$0] }
        let uphill = workout.grades.indices.filter { workout.grades[$0] > 2 }.map { workout.misses[$0] }
        guard flat.count >= minimumBandBlocks, uphill.count >= minimumBandBlocks,
              let up = VO2Statistics.mean(uphill), let level = VO2Statistics.mean(flat) else { return nil }
        return up - level
    }

    /// Test 3: the mean absolute miss is lower than the plain model's.
    func versusPlain(_ misses: [WorkoutMisses]) -> Verdict {
        guard !misses.isEmpty else { return .notEnoughData("no later workouts") }
        let model = VO2Statistics.mean(misses.compactMap { VO2Statistics.mean($0.misses.map(abs)) }) ?? 0
        let plain = VO2Statistics.mean(misses.compactMap { VO2Statistics.mean($0.plainMisses.map(abs)) }) ?? 0
        let detail = "mean absolute miss \(Self.format(model)) bpm against \(Self.format(plain)) bpm for the plain model"
        return model < plain ? .pass(detail) : .miss(detail)
    }

    static func verdict(center: Double, half: Double, label: String) -> Verdict {
        let interval = "\(label): \(format(center - half)) to \(format(center + half)) bpm"
        return (center - half >= -limitBpm && center + half <= limitBpm) ? .pass(interval) : .miss(interval)
    }

    static func format(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func regression(x: [Double], y: [Double]) -> (slope: Double, slopeSE: Double) {
        guard let meanX = VO2Statistics.mean(x), let meanY = VO2Statistics.mean(y), x.count > 2 else { return (0, .infinity) }
        let sxx = x.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard sxx > 0 else { return (0, .infinity) }
        let slope = zip(x, y).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) } / sxx
        let residuals = zip(x, y).reduce(0) { $0 + pow($1.1 - meanY - slope * ($1.0 - meanX), 2) }
        return (slope, (residuals / Double(x.count - 2) / sxx).squareRoot())
    }
}
