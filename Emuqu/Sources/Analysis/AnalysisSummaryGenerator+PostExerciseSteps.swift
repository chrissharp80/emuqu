// The steps shown after a workout, from how much of the day's capacity it used.

import Foundation

extension AnalysisSummaryGenerator {
    /// Post-exercise recovery tips when current readiness has dropped below
    /// the morning recovery score due to training done since the reading.
    /// The band word is the one the Training Readiness card shows, held by
    /// the same advice gate.
    func postExerciseSteps(readiness: Double, recoveryScore: Double) -> [String] {
        let label = ReadinessScoring.readinessLabel(
            for: RecoveryScoreCalculator.toTenScale(readiness), recoveryScore: recoveryScore,
            load: .preferring(live: liveLoadSnapshot, frozen: trainingContext ?? result.trainingContext)
        )
        var steps = sessionCostSteps(readiness: readiness, label: label)
        // Carry forward any relevant sleep tips from the morning analysis.
        if sleep.isShortSleep {
            let formatted = NarrativeLanguage.hoursMinutes(sleep.totalSleepMinutes)
            steps.append(String(localized: "You started the day on short sleep (\(formatted)) — extra rest tonight is important", bundle: NarrativeLanguage.bundle))
        }
        return steps
    }

    /// How much of today's capacity the session consumed, and what that means
    /// for the rest of the day.
    private func sessionCostSteps(readiness: Double, label: String) -> [String] {
        if readiness < StepThresholds.heavySessionReadiness { return heavySessionSteps(label: label) }
        if readiness < StepThresholds.moderateSessionReadiness { return moderateSessionSteps() }
        return PostExerciseCopy.lightSession(label: label)
    }

    private func heavySessionSteps(label: String) -> [String] {
        var steps: [String] = []
        // Heavy session — strong recovery advice
        steps.append(String(localized: "You've put in serious work today — prioritize recovery now", bundle: NarrativeLanguage.bundle))
        steps.append(String(localized: "Rehydrate and eat a balanced meal with protein within the next 2 hours", bundle: NarrativeLanguage.bundle))
        steps.append(PostExerciseCopy.avoidHardSession(label: label))
        if !sleep.isGoodSleep {
            steps.append(String(localized: "Sleep is critical for absorbing today's training — aim for 8+ hours tonight", bundle: NarrativeLanguage.bundle))
        }
        return steps
    }

    private func moderateSessionSteps() -> [String] {
        var steps: [String] = []
        // Moderate session — balanced advice
        steps.append(String(localized: "Good effort today — your body needs time to absorb the training load", bundle: NarrativeLanguage.bundle))
        steps.append(String(localized: "Rest and hydrate to get the most out of today's session", bundle: NarrativeLanguage.bundle))
        if !sleep.isGoodSleep {
            steps.append(String(localized: "Prioritize sleep tonight to accelerate recovery", bundle: NarrativeLanguage.bundle))
        }
        steps.append(String(localized: "Light movement like walking is fine, but skip intense training", bundle: NarrativeLanguage.bundle))
        return steps
    }
}
