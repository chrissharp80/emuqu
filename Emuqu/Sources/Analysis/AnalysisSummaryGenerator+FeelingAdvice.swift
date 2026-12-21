// Advice from the morning-feeling check-in: where feeling and HRV disagree,
// and what each tag means for the day's training.

import Foundation

extension AnalysisSummaryGenerator {
    // Divergence detection: morning feeling vs HRV-derived score.
    // Four quadrants (Saw et al. 2016): both signals carry independent
    // information; flagging disagreement is more useful than blending.
    // When tags are present, branch to tag-specific advice.
    func appendFeelingSteps(_ steps: inout [String], score: Double) {
        guard let feeling = session.morningFeeling else { return }
        let hrvGood = score >= StepThresholds.feelingHRVGoodScore
        if feeling <= 2 {
            let advice = feelBadAdvice(hrvGood: hrvGood, tags: session.morningFeelingTags ?? [], feeling: feeling)
            steps.insert(contentsOf: advice, at: 0)
        } else if !hrvGood, feeling >= 4 {
            // HRV suppressed but user feels fine — delayed autonomic recovery.
            steps.insert(FeelingCopy.feelGoodHRVLow(feeling: feeling), at: 0)
        }
    }

    /// Tag-specific recommendations for low-feeling mornings. Each tag routes
    /// to a distinct training decision backed by physiology:
    /// - Unwell → rest, without naming a condition (see `FeelingCopy.unwell`)
    /// - Allergies → mild autonomic effect, train expecting less
    /// - Hangover → alcohol suppresses the signal, keep training easy
    /// - Stomach → training waits until it settles
    /// - Sore → DOMS is mechanical, train other groups
    /// - Tired → general/CNS fatigue, easy day
    /// - Headache → light training, or none if it's bad
    /// - Stressed → psychogenic; exercise can buffer if HRV isn't suppressed
    /// - Down → gentle movement, social contact, sunlight, and a pointer to
    ///   someone to talk to
    /// Unwell, stomach and headache end with a check-with-a-doctor line.
    func feelBadAdvice(
        hrvGood: Bool,
        tags: [MorningFeelingTag],
        feeling: Int
    ) -> [String] {
        guard !tags.isEmpty else { return [FeelingCopy.genericFeelBad(hrvGood: hrvGood, feeling: feeling)] }
        var messages: [String] = []
        // The illness tag comes first — it's the one tag with a rest implication.
        if tags.contains(.infection) { messages.append(FeelingCopy.unwell(hrvGood: hrvGood)) }
        messages += otherTagAdvice(hrvGood: hrvGood, tags: tags)
        return messages
    }

    /// Everything other than the illness tag, in priority order. `.sore` and
    /// `.tired` are suppressed when illness is also tagged — the rest advice
    /// there already covers them.
    private func otherTagAdvice(hrvGood: Bool, tags: [MorningFeelingTag]) -> [String] {
        var messages: [String] = []
        if tags.contains(.stomach) { messages.append(FeelingCopy.stomach) }
        if tags.contains(.hangover) { messages.append(FeelingCopy.hangover(hrvGood: hrvGood)) }
        if tags.contains(.allergies) { messages.append(FeelingCopy.allergies) }
        if tags.contains(.sore), !tags.contains(.infection) { messages.append(FeelingCopy.sore(hrvGood: hrvGood)) }
        if tags.contains(.tired), !tags.contains(.infection) { messages.append(FeelingCopy.tired(hrvGood: hrvGood)) }
        if tags.contains(.headache) { messages.append(FeelingCopy.headache) }
        if tags.contains(.stressed) { messages.append(FeelingCopy.stressed(hrvGood: hrvGood)) }
        if tags.contains(.down) { messages.append(FeelingCopy.down(hrvGood: hrvGood)) }
        return messages
    }
}
