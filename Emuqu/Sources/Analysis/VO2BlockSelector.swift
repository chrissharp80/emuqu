import Foundation

/// One 15 s block compared with measured heart rate (sections 6.2 and 8).
struct VO2Comparison: Codable, Equatable, Sendable {
    var block: Int
    var readings: [VO2HeartRateReading]
    var measured: Double
    /// Heart-rate noise σ_HR for the sensor that recorded this block.
    var heartRateNoise: Double
    /// First and last step the block and its readings cover.
    var firstStep: Int
    var lastStep: Int
    var meanGrade: Double
    /// Total noise σ of section 9.1, set once per workout.
    var sigma: Double
}

/// Why a block was left out, kept with the block table (section 15).
enum VO2BlockReason: String, Codable, Sendable {
    case compared
    case paused
    case warmUp
    case lowEffort
    case doubtfulDemand
    case noHeartRate
    case filledWorkload
    case aboveRefusedMaximum
}

/// What section 8 decided for a workout.
struct VO2BlockSelection: Equatable, Sendable {
    var comparisons: [VO2Comparison]
    var reasons: [VO2BlockReason]
    /// Share of unpaused blocks with no valid heart rate.
    var missingHeartRateShare: Double
    /// Blocks that fail only the effort floor (for the escape rule).
    var lowEffortOnlyCount: Int
    /// Mean measured heart rate as a share of reserve over those blocks.
    var lowEffortReserveShare: Double?
    /// Blocks with valid heart rate, for choosing among duplicates.
    var validHeartRateBlocks: Int
}

/// Section 8: which blocks are compared. Measured heart rate never chooses
/// blocks; predicted effort comes from the estimate before the workout began.
struct VO2BlockSelector: Sendable {
    let model: VO2HeartRateModel
    let profile: VO2RecordingProfile
    let readings: [VO2HeartRateReading]
    let highestRefusedReading: Double?

    static let warmUpSeconds = 180.0
    static let effortFloor = 0.30
    static let flagLimit = 0.10
    static let flagMinimumTimeConstant = 90.0
    static let nativeMinimumSeconds = 10
    static let longestSpan = 30.0
    static let worstCorrectedBeatShare = 0.05

    var blockCount: Int { (model.steps.count + VO2Units.stepsPerBlock - 1) / VO2Units.stepsPerBlock }

    func select(prior: VO2Vector, effortVO2max: Double) -> VO2BlockSelection {
        let stepStatus = stepStatuses(prior: prior, effortVO2max: effortVO2max)
        let grouped = readingsByBlock()
        var builder = VO2BlockSelectionBuilder(blockCount: blockCount)
        for block in 0 ..< blockCount {
            let outcome = evaluate(block, readings: grouped[block] ?? [], status: stepStatus)
            builder.record(block, outcome: outcome, restingHeartRate: model.restingHeartRate, maxHeartRate: model.maxHeartRate)
        }
        return builder.selection
    }

    func stepRange(of block: Int) -> ClosedRange<Int> {
        let first = block * VO2Units.stepsPerBlock
        return first ... min(first + VO2Units.stepsPerBlock - 1, model.steps.count - 1)
    }

    func stepIndex(_ time: Double) -> Int {
        min(max(Int((time / VO2Units.stepSeconds).rounded(.down)), 0), model.steps.count - 1)
    }

    /// Steps a reading covers; a point reading covers its own step.
    func coveredSteps(_ reading: VO2HeartRateReading) -> ClosedRange<Int> {
        let first = stepIndex(reading.start)
        let last = reading.isSpan ? stepIndex(max(reading.start, reading.end - 0.001)) : first
        return first ... max(first, last)
    }

    private func readingsByBlock() -> [Int: [VO2HeartRateReading]] {
        let usable = readings.filter(isUsableReading)
        return Dictionary(grouping: usable) { stepIndex($0.midpoint) / VO2Units.stepsPerBlock }
    }

    func isUsableReading(_ reading: VO2HeartRateReading) -> Bool {
        guard reading.end - reading.start <= Self.longestSpan, reading.bpm > 0 else { return false }
        guard profile == .native, let share = reading.correctedBeatShare else { return true }
        return share <= Self.worstCorrectedBeatShare
    }
}

/// Per-step answers to conditions 1, 2, 3 and 5 of section 8.
struct VO2StepStatus: Equatable, Sendable {
    var isPastWarmUp: Bool
    var isAboveEffortFloor: Bool
    var isClearOfDoubt: Bool
    var hasMeasuredWorkload: Bool
    var isPaused: Bool

    var passesAllButEffort: Bool { isPastWarmUp && isClearOfDoubt && hasMeasuredWorkload }
    var passes: Bool { passesAllButEffort && isAboveEffortFloor }
}

/// A block's verdict before it is recorded.
struct VO2BlockOutcome: Sendable {
    var reason: VO2BlockReason
    var comparison: VO2Comparison?
    var hasValidHeartRate: Bool
    var isPaused: Bool
    var failsOnlyEffort: Bool
    var meanHeartRate: Double?
}

/// Collects block verdicts into a selection.
struct VO2BlockSelectionBuilder {
    private(set) var selection: VO2BlockSelection
    private var unpaused = 0
    private var missing = 0
    private var lowEffortReserveTotal = 0.0

    init(blockCount: Int) {
        selection = VO2BlockSelection(
            comparisons: [], reasons: Array(repeating: .paused, count: blockCount), missingHeartRateShare: 0,
            lowEffortOnlyCount: 0, lowEffortReserveShare: nil, validHeartRateBlocks: 0
        )
    }

    mutating func record(_ block: Int, outcome: VO2BlockOutcome, restingHeartRate: Double, maxHeartRate: Double) {
        selection.reasons[block] = outcome.reason
        if let comparison = outcome.comparison { selection.comparisons.append(comparison) }
        if !outcome.isPaused { unpaused += 1 }
        if !outcome.isPaused, !outcome.hasValidHeartRate { missing += 1 }
        if outcome.hasValidHeartRate { selection.validHeartRateBlocks += 1 }
        selection.missingHeartRateShare = unpaused > 0 ? Double(missing) / Double(unpaused) : 0
        guard outcome.failsOnlyEffort, let heartRate = outcome.meanHeartRate else { return }
        selection.lowEffortOnlyCount += 1
        lowEffortReserveTotal += (heartRate - restingHeartRate) / (maxHeartRate - restingHeartRate)
        selection.lowEffortReserveShare = lowEffortReserveTotal / Double(selection.lowEffortOnlyCount)
    }
}
