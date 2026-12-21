// The headline the summary opens with: the score it speaks for, its verdict, title and
// icon, and the "What This Means" explanation under it.

import Foundation

extension AnalysisSummaryGenerator {
    /// The Recovery Score (0-100) the headline speaks for: the session's
    /// frozen breakdown, else its stored 0-10 score. Nil for a reading that
    /// carries no recovery score.
    var compositeHeadlineScore: Double? {
        session.scoreBreakdown?.compositeScore ?? session.recoveryScore.map { $0 * 10 }
    }

    /// The headline speaks the Recovery Score's own verdict, so the summary
    /// title, the PDF card and the assistant never disagree with the ring. A
    /// reading without a recovery score falls back to the diagnostic score on
    /// the same ladder.
    var headlineScore: Double {
        compositeHeadlineScore ?? diagnosticScore
    }

    var headlineVerdict: ScoreVerdict { ScoreVerdict(score: headlineScore) }

    var analysisTitle: String { NarrativeLanguage.isEnglish ? headlineVerdict.word : headlineVerdict.localizedWord }

    var diagnosticIcon: String { headlineVerdict.glyphName }

    /// No training-load sentence: it said low activity lowered the score, and
    /// load is not part of the score. A reading the score replaced with the
    /// baseline is not graded: the explanation says what happened to it.
    var analysisExplanation: String {
        if let reason = hrvReplacedByBaseline { return ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true) }
        let inputs = explanationInputs
        switch hrvCategory {
        case .low: return ExplanationCopy.low(inputs)
        case .reduced: return ExplanationCopy.reduced(inputs)
        case .excellent: return ExplanationCopy.excellent(inputs)
        case .good: return ExplanationCopy.good(inputs)
        case .fair: return ExplanationCopy.fair(inputs)
        }
    }

    /// Everything the per-category builders read, gathered once.
    private var explanationInputs: ExplanationCopy.Inputs {
        let sleepFormatted = NarrativeLanguage.hoursMinutes(sleep.totalSleepMinutes)
        return ExplanationCopy.Inputs(
            rmssd: NarrativeLanguage.number(result.timeDomain.rmssd),
            stress: result.ansMetrics?.stressIndex,
            lfhf: result.frequencyDomain?.lfHfRatio,
            dfa: result.nonlinear.dfaAlpha1,
            // The age note only belongs to the population band.
            ageNote: canonicalBaselineRMSSD == nil ? populationAgePhrase.map { " (\($0))" } ?? "" : "",
            isShortSleep: sleep.isShortSleep,
            isGoodSleep: sleep.isGoodSleep,
            isFragmented: sleep.isFragmented,
            isConsolidated: result.isConsolidated ?? false,
            awakeMinutes: NarrativeLanguage.integer(sleep.awakeMinutes),
            sleepFormatted: sleepFormatted,
            sleepContext: sleepContextNote(sleepFormatted: sleepFormatted)
        )
    }

    /// The age band's phrase, mid-sentence; nil when no age was given.
    var populationAgePhrase: String? {
        let interpretation = ageAdjustedInterpretation
        guard interpretation.ageContext != nil else { return nil }
        return ExplanationCopy.agePhrase(interpretation.category)
    }

    /// The one sleep sentence appended to most category explanations — nil
    /// when no sleep was recorded, or when it was neither short nor fragmented
    /// nor inefficient.
    private func sleepContextNote(sleepFormatted: String) -> String? {
        guard sleep.totalSleepMinutes > 0 else { return nil }
        if sleep.isShortSleep {
            return String(localized: "Your short sleep (\(sleepFormatted)) is likely a major contributor.", bundle: NarrativeLanguage.bundle)
        }
        if sleep.isFragmented {
            let awake = NarrativeLanguage.integer(sleep.awakeMinutes)
            return String(localized: "Fragmented sleep (\(awake) min awake) may be reducing recovery quality.", bundle: NarrativeLanguage.bundle)
        }
        guard let efficiency = sleep.sleepEfficiency, efficiency < HRVThresholds.sleepEfficiencyLow else { return nil }
        let percent = NarrativeLanguage.integer(Int(efficiency.rounded()))
        return String(localized: "Low sleep efficiency (\(percent)%) limits restorative recovery.", bundle: NarrativeLanguage.bundle)
    }

}
