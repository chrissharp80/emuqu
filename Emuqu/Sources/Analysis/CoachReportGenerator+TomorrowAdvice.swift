// The Coach Report's advice for tomorrow: the load range, freshness (TSB)
// and heart rate drift.

import CoreLocation
import Foundation

extension CoachReportGenerator {
    /// The load range and freshness are read with this workout counted
    /// (`TrainingLoadSeries.afterWorkout`): the snapshot saved at Stop
    /// leaves it out, and tomorrow starts from the day's close.
    static func tomorrowParagraph(session: HRVSession, workoutLoad: Double) -> String {
        var bits: [String] = []
        if let snapshot = session.trainingSnapshot {
            let after = TrainingLoadSeries.afterWorkout(snapshot, load: workoutLoad)
            if after.ctl > 0 { bits.append(loadRangeAdvice(acwr: after.atl / after.ctl)) }
            if let tsb = freshnessAdvice(tsb: after.tsb) { bits.append(tsb) }
        }
        if let drift = (session.workoutMetadata?.samples).flatMap(WorkoutLiveTrends.hrDriftPercent), drift > 5 {
            let value = percent(drift, digits: 0)
            bits.append(String(localized: "HR drift was \(value) — revisit hydration and carb intake during long efforts; if heat was a factor, shift tomorrow earlier in the day.", bundle: LanguageManager.appBundle))
        }
        if bits.isEmpty {
            bits.append(String(localized: "No load-management flags from this session — execute the next session as planned.", bundle: LanguageManager.appBundle))
        }
        let body = bits.joined(separator: " ")
        return String(localized: "**For tomorrow:** \(body)", bundle: LanguageManager.appBundle)
    }

    /// Descriptive load-range copy instead of ACWR-by-name plus
    /// Gabbett "spike-injury zone" framing. The ratio drives the branch;
    /// the user-facing text describes what is observed.
    static func loadRangeAdvice(acwr: Double) -> String {
        // Banded exactly as the Training Load screen bands it (`ACWRBand`),
        // so the coach and the screen never disagree at an edge.
        switch ACWRBand(ratio: acwr) {
        case .sharpIncrease:
            return String(localized: "Recent training is well above your usual range. Plan an easy day or full rest tomorrow — heavier-than-usual load this week needs absorption time, regardless of how recovered HRV looks.", bundle: LanguageManager.appBundle)
        case .aboveUsual:
            return String(localized: "Recent training is running above your usual range. One more easy day this week before the next quality session.", bundle: LanguageManager.appBundle)
        case .maintenance, .inRange:
            return String(localized: "Recent training is within your usual range. The plan for your next sessions can stay as it is.", bundle: LanguageManager.appBundle)
        case .belowUsual:
            return String(localized: "Recent training is below your usual range. Room to add quality this week.", bundle: LanguageManager.appBundle)
        }
    }

    /// Nil in the neutral band, where TSB says nothing worth a sentence.
    /// "Tired" starts where the training advice gate's heavy accumulated
    /// fatigue does (`TrainingAdviceGate.heavyFatigueTSB`, −15), so the coach
    /// never prescribes recovery-only for a load the gate calls clear.
    static func freshnessAdvice(tsb: Double) -> String? {
        let value = decimal(tsb, digits: 0, signed: true)
        if tsb < TrainingAdviceGate.heavyFatigueTSB {
            return String(localized: "TSB is \(value) — meaningfully tired. Tomorrow should be aerobic recovery only.", bundle: LanguageManager.appBundle)
        }
        if tsb > 5 {
            return String(localized: "TSB is \(value) — fresh. Good window for the next quality session.", bundle: LanguageManager.appBundle)
        }
        return nil
    }
}
