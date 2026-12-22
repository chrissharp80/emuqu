// A dataset night's recovery factors as the app's stored breakdown.

@testable import Emuqu
import Foundation

/// The dataset's recovery factors as the app's stored breakdown. The
/// dataset scores a night as 72 base points plus each factor's points; the
/// app stores weighted 0-100 sub-scores. Each factor keeps its points in its
/// detail line and its sign as its impact; its sub-score is 50 plus twice
/// its points, so the factors rank as their points do.
enum FloEvalBreakdown {
    static func breakdown(_ night: FloEvalDataset.Overnight) -> RecoveryScoreCalculator.ScoreBreakdown {
        let factors = factorLines(night).map { key, label, detail in
            factor(label: label, detail: detail, points: night.recoveryFactors[key] ?? 0)
        }
        return RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: Double(night.recoveryScore0100), tier: 3, factors: factors,
            penalties: [], spo2PenaltyApplied: false
        )
    }

    private static func factorLines(_ night: FloEvalDataset.Overnight) -> [(key: String, label: String, detail: String)] {
        let base = night.recoveryFactors["base_points"] ?? 72
        return [
            ("hrv_vs_baseline_points", "HRV vs baseline", "RMSSD \(night.rmssdMs) ms against a baseline of \(night.baselineRmssdMs) ms"),
            ("resting_hr_vs_baseline_points", "Resting HR vs baseline", "resting heart rate \(Int(night.restingHrBpm)) bpm against a baseline of \(night.baselineRestingHrBpm) bpm"),
            ("sleep_duration_points", "Sleep duration", "\(night.totalSleepMinutes) minutes asleep"),
            ("prior_day_training_load_points", "Prior-day training load", "the previous day's training load")
        ].map { key, label, detail in (key, label, "\(detail): \(signed(night.recoveryFactors[key] ?? 0)) points on a base of \(base)") }
    }

    private static func factor(label: String, detail: String, points: Int) -> RecoveryScoreCalculator.ScoreFactor {
        let impact: RecoveryScoreCalculator.ScoreFactor.Impact = points < 0 ? .negative : points > 0 ? .positive : .neutral
        let score = min(100, max(0, 50 + 2 * Double(points)))
        return RecoveryScoreCalculator.ScoreFactor(label: label, detail: detail, score: score, weight: 0.25, impact: impact)
    }

    private static func signed(_ points: Int) -> String {
        points > 0 ? "+\(points)" : "\(points)"
    }
}
