import Foundation

/// One 5 s step of a prepared workout (section 4): what its demand is computed
/// from and every quality flag the block rules in section 8 read.
struct VO2Step: Codable, Equatable, Sendable {
    /// Clock seconds from the workout start to the start of the step.
    var time: Double
    var workload: VO2Workload
    /// Smoothed horizontal speed, m/s, when known.
    var horizontalSpeed: Double?
    var grade: Double
    var gradeSD: Double
    var gait: VO2Gait?
    var cadence: Double?
    var power: Double?
    var altitude: Double?
    /// The workload was carried over from an earlier step, not measured here.
    var isFilled: Bool
    /// Doubtful demand in the sense of section 4.
    var isDoubtful: Bool
    var isStanding: Bool
    var isPaused: Bool
    /// The lag restarts at its starting value on this step (section 4.6).
    var restartsLag: Bool
    /// Moving seconds before this step (section 4.6, used for drift).
    var movingSeconds: Double
    /// The flag of section 8, condition 3, before it is filtered.
    var blockFlag: Bool

    var midTime: Double { time + VO2Units.stepSeconds / 2 }
}

/// A step's raw speed state while speed is being prepared.
enum VO2SpeedState: Equatable, Sendable {
    case missing
    case standing
    case moving(Double)
    /// Removed as a jump or as a speed that cannot be walking.
    case removed

    var movingValue: Double? {
        if case let .moving(value) = self { return value }
        return nil
    }
}

/// A grade value with its standard error, or why there is none.
enum VO2GradeState: Equatable, Sendable {
    case measured(grade: Double, sd: Double)
    case held(grade: Double, sd: Double)
    case beforeFirstDistance
    case outOfRange
    case missing
}
