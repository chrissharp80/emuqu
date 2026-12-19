import Foundation

/// A weekly snapshot of `v` for the trend (section 12): its mean, variance,
/// covariance with the current state and the weight total at the time.
struct VO2Snapshot: Codable, Equatable, Sendable {
    var date: Date
    var mean: Double
    var variance: Double
    var crossCovariance: [Double]
    var weightTotal: Double
}

/// One trend window's consecutive weekly checks (section 12).
struct VO2TrendCounter: Codable, Equatable, Sendable {
    var weeksImproving = 0
    var weeksDeclining = 0
}

/// Section 8 escape from a starting estimate that is too high.
struct VO2EscapeState: Codable, Equatable, Sendable {
    var lowEffortStreak = 0
    var lowEffortReserveTotal = 0.0
    /// The share of exp(v) the effort floor uses while lowered; nil when normal.
    var loweredScale: Double?
    var usedSinceLowered = 0
}

/// Which resting heart-rate source is in use (section 4.5).
enum VO2RestingSource: String, Codable, Sendable {
    case appleHealthResting
    case overnightLow
}

/// The anchors applied, for labels and the range floor (section 13).
struct VO2AnchorRecord: Codable, Equatable, Sendable {
    var appliedIDs: Set<String> = []
    var latestLabTest: Date?
    var latestRampTest: Date?
    var hasRampTest: Bool { latestRampTest != nil }
}

/// The whole persistent state of the estimate (sections 7, 12, 13 and 15).
/// Elapsed time is committed only when the next event is processed.
struct VO2State: Codable, Equatable, Sendable {
    var belief: VO2Belief
    var date: Date
    /// ω, the running total of weight shifts in `v`.
    var weightTotal: Double
    var weightInUse: Double
    var snapshots: [VO2Snapshot]
    var missRatios: [Double]
    var trendWindows: [VO2TrendCounter]
    var escape: VO2EscapeState
    var lastMismatchInflation: Date?
    var anchors: VO2AnchorRecord
    /// Week starts that held a used workout or an applied anchor.
    var evidenceWeeks: Set<Date>
    var restingSource: VO2RestingSource?
    var lastRestingValue: Double?
    /// True from a treadmill lab start with no resting heart rate until the
    /// first one arrives and `j` is added (section 11).
    var awaitingFirstResting: Bool
    var consistencyDifferences: [Double]
    var parameterSetID: String

    /// Names the rules a stored estimate was built under. A stored estimate
    /// under another name is rebuilt from the workouts (`VO2EstimateStore`),
    /// so changing it applies a new rule, such as the grade windows
    /// (`VO2GradeEstimator.wideningFactors`), to every workout already read.
    static let parameterSet = "vo2-terrain-v2"
    static let snapshotLimit = 27
    static let missRatioLimit = 10

    init(belief: VO2Belief, date: Date, weightInUse: Double) {
        self.belief = belief
        self.date = date
        self.weightInUse = weightInUse
        weightTotal = 0
        snapshots = []
        missRatios = []
        trendWindows = [VO2TrendCounter(), VO2TrendCounter()]
        escape = VO2EscapeState()
        anchors = VO2AnchorRecord()
        evidenceWeeks = []
        consistencyDifferences = []
        awaitingFirstResting = false
        parameterSetID = Self.parameterSet
    }

    var logVO2max: Double { belief.mean[.logVO2max] }
    var logVO2maxVariance: Double { belief.covariance[0, 0] }
    var hasEvidence: Bool { !evidenceWeeks.isEmpty }
}
