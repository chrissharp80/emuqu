@testable import Emuqu
import Foundation

/// The persistent state with every weekly snapshot appended as an extra
/// entry, updated in one linear-Gaussian filter over all dates together.
/// Section 12 carries snapshots along beside the state instead; for linear
/// updates (anchors, body data) the two must agree exactly, which is what the
/// trend tests check.
struct VO2JointBelief {
    private(set) var belief: VO2Belief
    private(set) var snapshotDates: [Date] = []

    init(belief: VO2Belief) {
        self.belief = belief
    }

    var persistentMean: [Double] { Array(belief.mean.values.prefix(VO2Param.persistentCount)) }

    func snapshotMean(_ index: Int) -> Double {
        belief.mean.values[VO2Param.persistentCount + index]
    }

    func snapshotVariance(_ index: Int) -> Double {
        let entry = VO2Param.persistentCount + index
        return belief.covariance[entry, entry]
    }

    func snapshotCross(_ index: Int) -> [Double] {
        (0 ..< VO2Param.persistentCount).map { belief.covariance[$0, VO2Param.persistentCount + index] }
    }

    /// Section 7.4's daily variances, added to the persistent terms only.
    mutating func advance(days: Double) {
        guard days > 0 else { return }
        belief.covariance[0, 0] += VO2State.dailyVO2maxVariance * days
        for param in VO2State.driftingTerms {
            belief.covariance[param.rawValue, param.rawValue] += VO2State.dailyPersonalVariance * days
        }
    }

    /// A copy of `v` that never moves on its own again.
    mutating func snapshot(on date: Date) {
        let size = belief.mean.count
        var covariance = VO2Matrix(rows: size + 1, columns: size + 1)
        for row in 0 ..< size {
            for column in 0 ..< size { covariance[row, column] = belief.covariance[row, column] }
            covariance[row, size] = belief.covariance[row, 0]
            covariance[size, row] = belief.covariance[0, row]
        }
        covariance[size, size] = belief.covariance[0, 0]
        belief = VO2Belief(mean: VO2Vector(values: belief.mean.values + [belief.mean.values[0]]), covariance: covariance)
        snapshotDates.append(date)
    }

    /// One linear observation of the persistent terms.
    mutating func observe(row: [Double], value: Double, variance: Double) {
        let padded = row + Array(repeating: 0, count: belief.mean.count - row.count)
        belief = VO2AnchorUpdate.josephUpdate(belief, row: padded, value: value, variance: variance)
    }
}
