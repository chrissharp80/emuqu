import Foundation

extension VO2BlockSelector {
    /// Conditions 1, 2, 3 and 5 for every step, from the prior estimate.
    func stepStatuses(prior: VO2Vector, effortVO2max: Double) -> [VO2StepStatus] {
        let lags = model.lags(prior)
        let flags = filteredFlags(timeConstant: max(Self.flagMinimumTimeConstant, exp(prior[.logLag])))
        return model.steps.indices.map { index in
            let step = model.steps[index]
            return VO2StepStatus(
                isPastWarmUp: step.time >= Self.warmUpSeconds,
                isAboveEffortFloor: model.effort(lag: lags[index], vo2max: effortVO2max) > Self.effortFloor,
                isClearOfDoubt: flags[index] < Self.flagLimit,
                hasMeasuredWorkload: !step.isFilled && !step.isDoubtful,
                isPaused: step.isPaused
            )
        }
    }

    /// The doubtful-demand flag through the lag filter. It starts at 0 and
    /// restarts at 1 when the lag restarts after a long gap.
    func filteredFlags(timeConstant: Double) -> [Double] {
        let gain = 1 - exp(-VO2Units.stepSeconds / timeConstant)
        var level = 0.0
        return model.steps.map { step in
            let flag = step.blockFlag ? 1.0 : 0.0
            level = step.restartsLag ? 1 : level + gain * (flag - level)
            return level
        }
    }

    func evaluate(_ block: Int, readings: [VO2HeartRateReading], status: [VO2StepStatus]) -> VO2BlockOutcome {
        let range = stepRange(of: block)
        let isPaused = range.allSatisfy { status[$0].isPaused }
        let hasHeartRate = hasValidHeartRate(block, readings: readings)
        var outcome = VO2BlockOutcome(reason: .noHeartRate, comparison: nil, hasValidHeartRate: hasHeartRate, isPaused: isPaused, failsOnlyEffort: false, meanHeartRate: nil)
        if isPaused { outcome.reason = .paused; return outcome }
        guard hasHeartRate else { return outcome }
        outcome.meanHeartRate = readings.isEmpty ? nil : readings.map(\.bpm).reduce(0, +) / Double(readings.count)
        if isAboveRefusedMaximum(readings) { outcome.reason = .aboveRefusedMaximum; return outcome }
        outcome.reason = stepReason(range, status: status)
        outcome.failsOnlyEffort = outcome.reason == .lowEffort && !readings.isEmpty
        guard outcome.reason == .compared else { return outcome }
        let kept = readings.filter { coveredSteps($0).allSatisfy { status[$0].passes } }
        guard !kept.isEmpty else { outcome.reason = .noHeartRate; return outcome }
        outcome.comparison = comparison(block, readings: kept, range: range)
        return outcome
    }

    private func stepReason(_ range: ClosedRange<Int>, status: [VO2StepStatus]) -> VO2BlockReason {
        if !range.allSatisfy({ status[$0].isPastWarmUp }) { return .warmUp }
        if !range.allSatisfy({ status[$0].hasMeasuredWorkload }) { return .filledWorkload }
        if !range.allSatisfy({ status[$0].isClearOfDoubt }) { return .doubtfulDemand }
        if !range.allSatisfy({ status[$0].isAboveEffortFloor }) { return .lowEffort }
        return .compared
    }

    /// Native: at least 10 of 15 seconds present. Imported: at least one
    /// reading falls in the block or spans part of it.
    func hasValidHeartRate(_ block: Int, readings: [VO2HeartRateReading]) -> Bool {
        switch profile {
        case .native: return Set(readings.map { Int($0.start.rounded(.down)) }).count >= Self.nativeMinimumSeconds
        case .imported: return !readings.isEmpty || isSpannedByNeighbour(block)
        }
    }

    private func isSpannedByNeighbour(_ block: Int) -> Bool {
        let start = Double(block * VO2Units.stepsPerBlock) * VO2Units.stepSeconds
        let end = start + Double(VO2Units.stepsPerBlock) * VO2Units.stepSeconds
        return self.readings.contains { $0.isSpan && $0.start < end && $0.end > start && isUsableReading($0) }
    }

    /// While a refused reading above the maximum stands, a strap block at
    /// least 1 bpm above the maximum is invalid (section 9.4).
    private func isAboveRefusedMaximum(_ readings: [VO2HeartRateReading]) -> Bool {
        guard let refused = highestRefusedReading, refused > model.maxHeartRate,
              !readings.contains(where: \.isWrist), !readings.isEmpty else { return false }
        let mean = readings.map(\.bpm).reduce(0, +) / Double(readings.count)
        return mean >= model.maxHeartRate + 1
    }

    private func comparison(_ block: Int, readings: [VO2HeartRateReading], range: ClosedRange<Int>) -> VO2Comparison {
        let covered = readings.map(coveredSteps)
        let first = min(range.lowerBound, covered.map(\.lowerBound).min() ?? range.lowerBound)
        let last = max(range.upperBound, covered.map(\.upperBound).max() ?? range.upperBound)
        let grade = range.map { model.steps[$0].grade }.reduce(0, +) / Double(range.count)
        let wrist = profile == .imported || readings.contains(where: \.isWrist)
        return VO2Comparison(
            block: block, readings: readings, measured: readings.map(\.bpm).reduce(0, +) / Double(readings.count),
            heartRateNoise: wrist ? 5 : profile.strapNoise, firstStep: first, lastStep: last, meanGrade: grade, sigma: 0
        )
    }
}
