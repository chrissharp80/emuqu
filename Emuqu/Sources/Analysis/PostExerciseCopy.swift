// The readiness-band sentences shown after a workout.

import Foundation

/// The readiness-band sentences after a workout. One sentence per band
/// rather than a label dropped into a sentence, so each language can inflect
/// it. `label` is `RecoveryScoreCalculator.readinessLabel`'s English word.
enum PostExerciseCopy {
    static func avoidHardSession(label: String) -> String {
        switch label {
        case ReadinessScoring.Band.ready: String(localized: "Avoid another hard session until readiness recovers (currently ready)", bundle: NarrativeLanguage.bundle)
        case ReadinessScoring.Band.moderate: String(localized: "Avoid another hard session until readiness recovers (currently moderate)", bundle: NarrativeLanguage.bundle)
        case ReadinessScoring.Band.fatigued: String(localized: "Avoid another hard session until readiness recovers (currently fatigued)", bundle: NarrativeLanguage.bundle)
        default: String(localized: "Avoid another hard session until readiness recovers (currently rest)", bundle: NarrativeLanguage.bundle)
        }
    }

    /// Still some capacity left. Reached only at readiness 50 or more
    /// (`sessionCostSteps`), where the label is "Ready" (7.0+ of 10) or
    /// "Moderate" (4.5+), so those are the only two sentences.
    static func lightSession(label: String) -> [String] {
        let used = label == ReadinessScoring.Band.ready
            ? String(localized: "You've used some capacity today — readiness is now ready", bundle: NarrativeLanguage.bundle)
            : String(localized: "You've used some capacity today — readiness is now moderate", bundle: NarrativeLanguage.bundle)
        return [used, String(localized: "A light session later is possible if you feel good, but listen to your body", bundle: NarrativeLanguage.bundle)]
    }
}
