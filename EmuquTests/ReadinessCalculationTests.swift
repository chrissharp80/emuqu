@testable import Emuqu
import XCTest

/// Tests for `ReadinessScoring.calculateReadiness`: the morning recovery
/// score less the pull of training since the reading, read through the
/// capacity map against CTL.
final class ReadinessCalculationTests: XCTestCase {
    private typealias Load = RecoveryScoreCalculator.WorkoutLoad

    /// The pull the first segment of the capacity map gives for an acute
    /// load at a CTL at or above the floor: 15 points per 0.8 of ratio.
    private func firstSegmentPull(acute: Double, ctl: Double) -> Double {
        15 * (acute / ctl) / 0.8
    }

    // MARK: - The morning anchor

    /// Nothing trained since the reading: readiness is the recovery score,
    /// at every fitness base.
    func testNoTrainingSinceTheReadingReadsTheRecoveryScore() {
        for ctl in [0.0, 5, 14, 29.3, 60, 120] {
            for recovery in [12.0, 55, 80, 98] {
                let readiness = ReadinessScoring.calculateReadiness(recoveryScore: recovery, todayTrimp: 0, ctl: ctl)
                XCTAssertEqual(readiness, recovery, accuracy: 1e-9, "CTL \(ctl), recovery \(recovery)")
            }
        }
    }

    func testTheTrainingPenaltyIsZeroWithNoLoad() {
        XCTAssertEqual(ReadinessScoring.trainingPenalty(ctl: 30, acuteFatigue: 0), 0, accuracy: 1e-9)
    }

    // MARK: - Training since the reading

    func testAWorkoutSinceTheReadingTakesItsPullOffTheMorningScore() {
        let loads = [Load(hoursAgo: 1, trimp: 100)]
        let readiness = ReadinessScoring.calculateReadiness(
            recoveryScore: 80, todayTrimp: 100, ctl: 40, recentWorkoutLoads: loads
        )
        let acute = 100 * 0.30 * exp(-1.0 / 24)
        XCTAssertEqual(readiness, 80 - firstSegmentPull(acute: acute, ctl: 40), accuracy: 1e-9)
    }

    /// Without per-workout loads, today's load counts flat at 0.35.
    func testWithoutWorkoutLoadsTodaysLoadCountsFlat() {
        let readiness = ReadinessScoring.calculateReadiness(recoveryScore: 80, todayTrimp: 100, ctl: 40)
        // ratio 35 / 40 = 0.875: 85 − 15 × (0.075 / 0.2) on the second segment.
        XCTAssertEqual(readiness, 80 - (100 - (85 - 15 * 0.075 / 0.2)), accuracy: 1e-9)
    }

    func testTheSameWorkoutCostsAFitUserLess() {
        let loads = [Load(hoursAgo: 2, trimp: 120)]
        let fit = ReadinessScoring.calculateReadiness(recoveryScore: 85, todayTrimp: 120, ctl: 70, recentWorkoutLoads: loads)
        let unfit = ReadinessScoring.calculateReadiness(recoveryScore: 85, todayTrimp: 120, ctl: 20, recentWorkoutLoads: loads)
        XCTAssertGreaterThan(fit, unfit)
        XCTAssertLessThan(fit, 85)
    }

    /// Below the floor the load is read against one threshold hour a week,
    /// so a beginner's walk is not an extreme overload.
    func testTheCTLFloorReadsABeginnerAgainstOneThresholdHourAWeek() {
        let floor = RecoveryScoreConstants.Readiness.capacityRatioCTLFloor
        let loads = [Load(hoursAgo: 1, trimp: 30)]
        let atZero = ReadinessScoring.calculateReadiness(recoveryScore: 80, todayTrimp: 30, ctl: 0, recentWorkoutLoads: loads)
        let atFloor = ReadinessScoring.calculateReadiness(recoveryScore: 80, todayTrimp: 30, ctl: floor, recentWorkoutLoads: loads)
        XCTAssertEqual(atZero, atFloor, accuracy: 1e-9)
        XCTAssertGreaterThan(atZero, 65)
    }

    func testThePenaltyGrowsWithLoadAndShrinksWithFitness() {
        var previous = 0.0
        for acute in stride(from: 0.0, through: 120, by: 2) {
            let penalty = ReadinessScoring.trainingPenalty(ctl: 30, acuteFatigue: acute)
            XCTAssertGreaterThanOrEqual(penalty, previous - 1e-9, "acute \(acute)")
            previous = penalty
        }
        var fitter = Double.infinity
        for ctl in stride(from: 0.0, through: 120, by: 2) {
            let penalty = ReadinessScoring.trainingPenalty(ctl: ctl, acuteFatigue: 25)
            XCTAssertLessThanOrEqual(penalty, fitter + 1e-9, "CTL \(ctl)")
            fitter = penalty
        }
    }

    // MARK: - Bounds

    func testReadinessIsClampedAtZero() {
        let loads = [Load(hoursAgo: 0.5, trimp: 600)]
        let readiness = ReadinessScoring.calculateReadiness(recoveryScore: 10, todayTrimp: 600, ctl: 20, recentWorkoutLoads: loads)
        XCTAssertEqual(readiness, 0)
    }

    /// `min(100, x)` passes a NaN or infinity through as 100, so a broken
    /// input would read as fully ready. A non-finite result degrades to the
    /// midpoint instead.
    func testNonFiniteResultDegradesToTheMidpointNotFullyReady() {
        XCTAssertEqual(ReadinessScoring.calculateReadiness(recoveryScore: .infinity, todayTrimp: 0, ctl: 40), 50)
        XCTAssertEqual(ReadinessScoring.calculateReadiness(recoveryScore: 80, todayTrimp: .nan, ctl: 40), 50)
    }
}
