// The Coach Report's effort verdict (mean heart rate, mean alpha1) and its
// physiology paragraph (decoupling, heart rate and cadence drift).

import CoreLocation
import Foundation

extension CoachReportGenerator {
    /// The session's effort (`MeasuredEffort`), then its mean heart rate and
    /// mean α1. Nil when none of them was recorded.
    static func openingVerdict(session _: HRVSession, meta: WorkoutMetadata, userMaxHR: Int) -> String? {
        let measured = MeasuredEffort(samples: meta.samples ?? [], userMaxHR: userMaxHR)
        let sentences = [
            measured.map { String(localized: "**Verdict:** \($0.verdict).", bundle: LanguageManager.appBundle) },
            meanHeartRateSentence(meta: meta, userMaxHR: userMaxHR),
            meanAlpha1Sentence(meta: meta, effort: measured?.effort)
        ].compactMap { $0 }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    private static func meanHeartRateSentence(meta: WorkoutMetadata, userMaxHR: Int) -> String? {
        guard let avg = meanHeartRate(meta), userMaxHR > 0 else { return nil }
        let bpm = Int(round(avg)), pctOfMax = Int(round(avg / Double(userMaxHR) * 100))
        return String(localized: "You averaged \(bpm) bpm, \(pctOfMax)% of your max.", bundle: LanguageManager.appBundle)
    }

    /// The mean α1's sentence, given only when the mean falls in the
    /// verdict's band: an interval session can average in the easy band, and
    /// the two sentences would then name it differently.
    private static func meanAlpha1Sentence(meta: WorkoutMetadata, effort: SessionEffort?) -> String? {
        let alphas = (meta.samples ?? []).compactMap { $0.alpha1 }
        guard !alphas.isEmpty else { return nil }
        let avg = alphas.reduce(0, +) / Double(alphas.count)
        guard effort?.band == LiveDFAAnalyzer.Band.display(alpha1: avg) else { return nil }
        return alpha1Verdict(avg)
    }

    /// Mean of the session's heart-rate samples, ignoring the zeros a strap
    /// dropout records (as `WorkoutHistoryBaselines` does for the baseline).
    /// Nil without a positive sample.
    static func meanHeartRate(_ meta: WorkoutMetadata) -> Double? {
        let hrs = (meta.samples ?? []).compactMap { $0.heartRate }.filter { $0 > 0 }
        guard !hrs.isEmpty else { return nil }
        return Double(hrs.reduce(0, +)) / Double(hrs.count)
    }

    static func alpha1Verdict(_ avgAlpha: Double?) -> String? {
        guard let a = avgAlpha else { return nil }
        let alpha = decimal(a, digits: 2)
        if a >= 0.75 {
            return String(localized: "Your DFA α1 sat at \(alpha) — in the easy band (0.75 or above), an estimate of work below the aerobic threshold.", bundle: LanguageManager.appBundle)
        }
        if a >= 0.50 {
            return String(localized: "DFA α1 averaged \(alpha), in the threshold band (0.50–0.75) — a directional sign of tempo-level work.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "DFA α1 averaged \(alpha) — the hard efforts pulled it below 0.50, so this counts as a hard day.", bundle: LanguageManager.appBundle)
    }

    static func physiologyParagraph(meta: WorkoutMetadata, userMaxHR _: Int) -> String? {
        let bits = [
            decouplingSentence(meta: meta),
            heartRateDriftSentence(meta: meta),
            cadenceDriftSentence(meta: meta)
        ].compactMap { $0 }
        guard !bits.isEmpty else { return nil }
        let body = bits.joined(separator: " ")
        return String(localized: "**What your body did:** \(body)", bundle: LanguageManager.appBundle)
    }

    static func decouplingSentence(meta: WorkoutMetadata) -> String? {
        guard let dec = meta.decouplingPercent else { return nil }
        guard meta.decouplingMeasuresDrift else { return decouplingPaceChangedSentence(bundle: LanguageManager.appBundle) }
        if dec >= 5 {
            let value = percent(dec)
            return String(localized: "Aerobic decoupling came in at \(value) — your HR drifted up faster than your pace, which is a fueling, heat, or fatigue signal. The body had to recruit more cardiac output to hold the same workload.", bundle: LanguageManager.appBundle)
        }
        let value = percent(dec, signed: true)
        return String(localized: "Pa:Hr decoupling was \(value) — well coupled, meaning your cardiovascular system held the workload cleanly through the whole session. Aerobic fitness held up.", bundle: LanguageManager.appBundle)
    }

    static func heartRateDriftSentence(meta: WorkoutMetadata) -> String? {
        guard let samples = meta.samples,
              let drift = WorkoutLiveTrends.hrDriftPercent(samples: samples), drift > 0 else { return nil }
        let value = percent(drift, signed: true)
        if drift > 5 {
            return String(localized: "HR drifted \(value) from the first quarter to the last — at the same effort, your heart had to work harder near the end. Most likely cause is dehydration or heat; second most likely is glycogen depletion if this was over an hour.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "HR drift was \(value) — within normal range for steady aerobic work.", bundle: LanguageManager.appBundle)
    }

    static func cadenceDriftSentence(meta: WorkoutMetadata) -> String? {
        let cads = (meta.samples ?? []).compactMap { $0.cadenceStepsPerMin }.filter { $0 > 0 }
        guard !cads.isEmpty,
              let driftCad = WorkoutLiveTrends.cadenceDriftSpm(samples: meta.samples ?? []),
              abs(driftCad) >= 3 else { return nil }
        let avgCad = Int(round(cads.reduce(0, +) / Double(cads.count)))
        let change = decimal(abs(driftCad), digits: 1)
        if driftCad > 0 {
            return String(localized: "Cadence averaged \(avgCad) spm and rose by \(change) by the last quarter. Cadence climbing as fatigue sets in usually means your stride shortened — common in the back third of long efforts.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Cadence averaged \(avgCad) spm and dropped by \(change) by the last quarter. Cadence falling near the end is a fatigue signal — your stride lengthened or you slowed without realising it.", bundle: LanguageManager.appBundle)
    }
}
