@testable import Emuqu
import XCTest

// The decay of the pull of training since the morning reading, split out of
// `ReadinessCalculationTests.swift` to keep each file to one subject.
// XCTest discovers test methods declared in an extension exactly as it does
// ones in the class body.

extension ReadinessCalculationTests {
    // MARK: - Acute-fatigue decay

    /// τ is the day the autonomic recovery review gives for low-intensity
    /// exercise (Stanley et al. 2013).
    func testTheDecayConstantIsADay() {
        XCTAssertEqual(RecoveryScoreConstants.Readiness.acuteFatigueTauHours, 24)
    }

    /// On the map's first segment the pull is proportional to the acute
    /// load, so a day later e⁻¹ of it remains, two days later e⁻².
    func testThePullDecaysByTheDayConstant() {
        func pull(hoursAgo: Double) -> Double {
            let loads = [RecoveryScoreCalculator.WorkoutLoad(hoursAgo: hoursAgo, trimp: 80)]
            return 80 - ReadinessScoring.calculateReadiness(recoveryScore: 80, todayTrimp: 80, ctl: 60, recentWorkoutLoads: loads)
        }
        let start = pull(hoursAgo: 0)
        XCTAssertGreaterThan(start, 0)
        XCTAssertEqual(pull(hoursAgo: 24) / start, exp(-1), accuracy: 1e-9)
        XCTAssertEqual(pull(hoursAgo: 48) / start, exp(-2), accuracy: 1e-9)
    }

    /// Hour by hour after a hard session readiness climbs back toward the
    /// morning score without a step: no cliff at midnight or anywhere else.
    func testReadinessClimbsBackSmoothlyHourByHour() {
        var previous = -Double.infinity
        for hour in 0 ... 72 {
            let loads = [RecoveryScoreCalculator.WorkoutLoad(hoursAgo: Double(hour), trimp: 150)]
            let readiness = ReadinessScoring.calculateReadiness(recoveryScore: 85, todayTrimp: 0, ctl: 35, recentWorkoutLoads: loads)
            XCTAssertGreaterThanOrEqual(readiness, previous, "hour \(hour)")
            XCTAssertLessThanOrEqual(readiness, 85, "hour \(hour)")
            if previous.isFinite { XCTAssertLessThan(readiness - previous, 4, "hour \(hour)") }
            previous = readiness
        }
    }

    /// Two workouts since the reading add their decayed loads.
    func testWorkoutsSinceTheReadingAddTheirDecayedLoads() {
        let loads = [
            RecoveryScoreCalculator.WorkoutLoad(hoursAgo: 2, trimp: 40),
            RecoveryScoreCalculator.WorkoutLoad(hoursAgo: 6, trimp: 30)
        ]
        let raw = ReadinessScoring.rawAcuteFatigue(todayTrimp: 0, recentWorkoutLoads: loads)
        XCTAssertEqual(raw, 40 * exp(-2.0 / 24) + 30 * exp(-6.0 / 24), accuracy: 1e-9)
    }
}
