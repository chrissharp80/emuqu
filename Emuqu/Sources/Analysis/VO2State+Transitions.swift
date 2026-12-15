import Foundation

extension VO2State {
    static let dailyVO2maxVariance = 0.008 * 0.008
    static let dailyPersonalVariance = 0.0015 * 0.0015
    static let weightShiftVariance = 0.01 * 0.01
    static let mismatchVariance = 0.02 * 0.02
    static let mismatchSpacingDays = 14.0
    static let secondsPerDay = 86_400.0
    static let driftingTerms: [VO2Param] = [.walkEconomy, .runEconomy, .walkHill, .runHill, .cyclingEfficiency, .bikeOffset, .rampBias]

    /// Section 7.4: commit elapsed time. The snapshots are unchanged, because
    /// independent drift does not change the covariance with the past.
    func advanced(to newDate: Date) -> VO2State {
        var copy = self
        let days = max(0, newDate.timeIntervalSince(date) / Self.secondsPerDay)
        copy.date = max(date, newDate)
        guard days > 0 else { return copy }
        copy.belief.covariance[0, 0] += Self.dailyVO2maxVariance * days
        for param in Self.driftingTerms {
            copy.belief.covariance[param.rawValue, param.rawValue] += Self.dailyPersonalVariance * days
        }
        return copy
    }

    /// Section 11: the first resting heart rate after a treadmill lab start
    /// without one adds `j` to the economy terms and becomes the resting
    /// value in use. Elapsed time is committed first, as for every event.
    func receivingFirstResting(_ value: Double, source: VO2RestingSource, doubt: Double) -> VO2State {
        guard awaitingFirstResting else { return self }
        var copy = self
        copy.belief.covariance = VO2StartingBelief.addingMaxHeartRateDoubt(belief.covariance, doubt: doubt)
        copy.restingSource = source
        copy.lastRestingValue = value
        copy.awaitingFirstResting = false
        return copy
    }

    /// Section 7.4: when the weight in use changes, v moves by ln(old/new),
    /// held to its range, and ω counts only the part applied.
    func shiftingWeight(to newWeight: Double) -> VO2State {
        var copy = self
        let current = belief.mean[.logVO2max]
        let shifted = VO2Param.logVO2max.clamp(current + log(weightInUse / newWeight))
        copy.belief.mean[.logVO2max] = shifted
        copy.belief.covariance[0, 0] += Self.weightShiftVariance
        copy.weightTotal += shifted - current
        copy.weightInUse = newWeight
        return copy
    }

    /// Section 9.3: a workout that does not match raises Var(v), at most
    /// once in 14 days.
    func inflatingAfterMismatch(on day: Date) -> VO2State {
        if let last = lastMismatchInflation, day.timeIntervalSince(last) < Self.mismatchSpacingDays * Self.secondsPerDay { return self }
        var copy = self
        copy.belief.covariance[0, 0] += Self.mismatchVariance
        copy.lastMismatchInflation = day
        return copy
    }

    /// Replaces the belief after a workout, an anchor or a body-data
    /// observation, carrying every snapshot along (section 12):
    /// B = P0⁻¹·C, v_s += Bᵀ(x1 − x0), S −= Bᵀ(P0 − P1)B, C = P1·B.
    func replacingBelief(with updated: VO2Belief) -> VO2State {
        var copy = self
        copy.belief = VO2Belief(mean: updated.mean, covariance: updated.covariance.symmetrized)
        guard let precision = VO2Linear.inverse(belief.covariance) else {
            debugLog("[VO2State] covariance not invertible; trend snapshots not carried for this update", level: .warning)
            return copy
        }
        let meanChange = VO2Linear.subtract(updated.mean.values, belief.mean.values)
        let covarianceChange = belief.covariance - updated.covariance
        copy.snapshots = snapshots.map { snapshot in
            var moved = snapshot
            let gain = precision * snapshot.crossCovariance
            moved.mean += VO2Linear.dot(gain, meanChange)
            moved.variance = max(0, moved.variance - VO2Linear.dot(gain, covarianceChange * gain))
            moved.crossCovariance = updated.covariance * gain
            return moved
        }
        return copy
    }

    /// Section 12: a snapshot of v at the start of a week; the last 27 are kept.
    func takingSnapshot(at weekStart: Date) -> VO2State {
        var copy = self
        let snapshot = VO2Snapshot(
            date: weekStart, mean: belief.mean[.logVO2max], variance: belief.covariance[0, 0],
            crossCovariance: belief.covariance.column(0), weightTotal: weightTotal
        )
        copy.snapshots = Array((snapshots + [snapshot]).suffix(Self.snapshotLimit))
        return copy
    }

    /// Records a used workout's d̄²/E; the last ten are kept.
    func recordingMiss(_ ratio: Double?) -> VO2State {
        guard let ratio, ratio.isFinite else { return self }
        var copy = self
        copy.missRatios = Array((missRatios + [ratio]).suffix(Self.missRatioLimit))
        return copy
    }
}
