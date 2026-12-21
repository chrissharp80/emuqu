// Recovery-score fixtures: a scored pass, a score with its sleep and vitals,
// and nights told apart by one value.

@testable import Emuqu
import MachO
import XCTest

extension RecoveryScoreCalculator.ScoreOutcome {
    /// The breakdown of a pass the test expects to score. An unscored pass
    /// fails the test and hands back its display copy, so the assertions
    /// after it still run and report what they see.
    var scoredForTest: RecoveryScoreCalculator.ScoreBreakdown {
        guard let breakdown else {
            XCTFail("expected a scored pass; the calculator returned .notScored")
            return displayBreakdown
        }
        return breakdown
    }
}

extension RecoveryScoreOutcome {
    /// A score of `score` with the sleep and vitals it was scored against:
    /// what a merge's scoring returns when it read those before a refresh
    /// wrote newer ones.
    static func scored(_ score: Double, sleep: SleepData?, vitals: RecoveryVitals?) -> RecoveryScoreOutcome {
        let breakdown = RecoveryScoreCalculator.calculateWithBreakdown(
            RecoveryScoreCalculator.ScoreInputs(
                hrvReadiness: nil, rmssd: 45, meanHR: 52, dfaAlpha1: 0.85, baselineStats: nil,
                sleepData: nil, vitals: nil, typicalSleepHours: 7.5
            ),
            trainingContext: nil,
            config: RecoveryScoreCalculator.ScoringConfiguration(
                enableTrainingLoadIntegration: false, isOnTrainingBreak: false,
                enableSleepIntegration: false, penalizeMissingSleep: false, userAge: 40
            ),
            referenceDate: Date()
        ).scoredForTest
        return RecoveryScoreOutcome(score: score, breakdown: breakdown, sleepSnapshot: sleep, vitalsSnapshot: vitals, trainingContext: nil)
    }
}

extension SleepData {
    /// A night's sleep told apart from another by its time in bed.
    static func inBed(_ minutes: Int) -> SleepData {
        SleepData(date: Date(), totalSleepMinutes: minutes, inBedMinutes: minutes, awakeMinutes: 0, sleepEfficiency: 100, boundarySource: .recordingBounds)
    }
}

extension RecoveryVitals {
    /// A night's vitals told apart from another by the respiratory rate.
    static func breathing(_ rate: Double) -> RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: rate, respiratoryRateBaseline: 14, oxygenSaturation: 97, oxygenSaturationMin: 93,
            wristTemperature: 0.2, wristTemperatureBaseline: 0.1, restingHeartRate: nil
        )
    }
}
