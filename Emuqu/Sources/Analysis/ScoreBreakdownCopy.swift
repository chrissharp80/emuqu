import Foundation

/// The words of a recovery score breakdown, in `NarrativeLanguage`: the
/// one-paragraph advice (`ScoreBreakdown.message`) and the penalty lines.
///
/// Factor labels are fixed English identifiers ("HRV", "Sleep", "Vitals").
/// English writes them lowercased mid-sentence, as it always has; every other
/// language names the factor as its row is titled, and each translation is
/// phrased so a name dropped in needs no article or agreement.
enum ScoreBreakdownCopy {
    typealias Breakdown = RecoveryScoreCalculator.ScoreBreakdown
    typealias Factor = RecoveryScoreCalculator.ScoreFactor

    /// The English SpO₂ line every record scored before the lines were
    /// localized carries.
    private static let englishSpO2Prefix = "Low blood oxygen"

    static var lowBloodOxygenPenalty: String {
        lowBloodOxygenLine(points: Int(RecoveryScoreConstants.Vitals.spo2Penalty))
    }

    static var missingSleepPenalty: String {
        missingSleepLine(points: Int(RecoveryScoreConstants.missingSleepPenalty))
    }

    private static func lowBloodOxygenLine(points: Int) -> String {
        String(localized: "Low blood oxygen (−\(points))", bundle: NarrativeLanguage.bundle)
    }

    private static func missingSleepLine(points: Int) -> String {
        String(localized: "No sleep data (−\(points))", bundle: NarrativeLanguage.bundle)
    }

    /// Whether English penalty lines include the SpO₂ deduction.
    static func listsEnglishSpO2Penalty(_ penalties: [String]) -> Bool {
        penalties.contains { $0.hasPrefix(englishSpO2Prefix) }
    }

    /// A stored penalty line re-worded in `NarrativeLanguage`. A line is
    /// stored in the language the night was scored in — English before the
    /// lines were localized, else that night's app language, or another
    /// device's after an iCloud sync — so it is recognised by its name in any
    /// language the app ships. A line no shipped language recognises is
    /// shown as stored. The points are the ones the line was stored with —
    /// what was actually deducted that night — not today's constant; the
    /// constant stands in only for a line that names no number.
    static func displayPenalty(_ line: String) -> String {
        switch storedPenaltyNames[penaltyName(line)] {
        case .lowBloodOxygen?:
            lowBloodOxygenLine(points: storedPoints(line) ?? Int(RecoveryScoreConstants.Vitals.spo2Penalty))
        case .missingSleep?:
            missingSleepLine(points: storedPoints(line) ?? Int(RecoveryScoreConstants.missingSleepPenalty))
        case nil: line
        }
    }

    /// The N of a stored line's " (−N)", read in whichever digits the line
    /// was written in. Nil when the line names no number.
    private static func storedPoints(_ line: String) -> Int? {
        guard let tail = line.components(separatedBy: " (").dropFirst().first else { return nil }
        let digits = tail.compactMap(\.wholeNumberValue)
        guard !digits.isEmpty else { return nil }
        return digits.reduce(0) { $0 * 10 + $1 }
    }

    private enum PenaltyKind: Sendable {
        case lowBloodOxygen
        case missingSleep
    }

    /// The name part of a penalty line: everything before its " (−N)".
    private static func penaltyName(_ line: String) -> String {
        line.components(separatedBy: " (").first ?? line
    }

    /// Each penalty's name in every language the app ships, built once from
    /// the catalogue's own translations.
    private static let storedPenaltyNames: [String: PenaltyKind] = {
        var names: [String: PenaltyKind] = [englishSpO2Prefix: .lowBloodOxygen, "No sleep data": .missingSleep]
        for bundle in shippedLanguageBundles() {
            let spo2Points = Int(RecoveryScoreConstants.Vitals.spo2Penalty)
            let sleepPoints = Int(RecoveryScoreConstants.missingSleepPenalty)
            names[penaltyName(String(localized: "Low blood oxygen (−\(spo2Points))", bundle: bundle))] = .lowBloodOxygen
            names[penaltyName(String(localized: "No sleep data (−\(sleepPoints))", bundle: bundle))] = .missingSleep
        }
        return names
    }()

    /// One bundle per `.lproj` the app ships.
    private static func shippedLanguageBundles() -> [Bundle] {
        Bundle.main.localizations.compactMap { language in
            Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
        }
    }

    /// The message without knowing the training load. "Go hard" needs the
    /// load to be clear, so without one this never says it.
    static func message(for breakdown: Breakdown) -> String {
        message(for: breakdown, advice: nil)
    }

    /// The message with the training advice gate's read of the load
    /// (`TrainingAdviceGate.level`): a sharp load increase or heavy
    /// accumulated fatigue turns a strong score's message to an easier
    /// session, and only a clear load allows "Go hard". Nil when the caller
    /// has no load to give.
    ///
    /// Only factors that carry weight are judged (`scoredFactors`): in
    /// Comeback mode the Vitals row is listed at weight 0 and contributes
    /// nothing, so it is never named as what holds the score back or up.
    ///
    /// Training since the reading that pulled readiness down
    /// (`.trainedSinceReading`) turns a strong score's message to letting
    /// that work absorb, as the Dashboard words it. `advice` is nil when the
    /// caller has no load to give.
    static func message(for breakdown: Breakdown, advice: TrainingAdviceGate.Assessment?) -> String {
        let weakest = scoredFactors(breakdown).min(by: { $0.score < $1.score })
        let strongest = scoredFactors(breakdown).max(by: { $0.score < $1.score })
        if let penalised = vitalsPenaltyMessage(breakdown, weakest: weakest) { return penalised }
        if let drifted = baselineDriftMessage(breakdown) { return drifted }
        return bandMessage(breakdown, weakest: weakest, strongest: strongest, advice: advice)
    }

    /// The factors that contribute to the composite: every factor with a
    /// weight above zero.
    private static func scoredFactors(_ breakdown: Breakdown) -> [Factor] {
        breakdown.factors.filter { $0.weight > 0 }
    }

    // MARK: - Penalties and drift

    /// When a penalty is dragging the score below what the factors alone
    /// would give, say which one and by how much. The SpO₂ wording is used
    /// only when the SpO₂ penalty is the only one that applied.
    private static func vitalsPenaltyMessage(_ breakdown: Breakdown, weakest: Factor?) -> String? {
        guard !breakdown.penalties.isEmpty, breakdown.gapFromFactors > 1 else { return nil }
        let points = Int(breakdown.gapFromFactors.rounded())
        let onlySpO2 = breakdown.spo2PenaltyApplied && breakdown.penalties.count == 1
        if scoredFactors(breakdown).allSatisfy({ $0.score >= 60 }) {
            guard !onlySpO2 else {
                return String(localized: "Your component scores are strong, but a SpO₂ reading below 95% reduced your score by \(points) points. Check the SpO₂ value in your vitals.", bundle: NarrativeLanguage.bundle)
            }
            let list = penaltyList(breakdown.penalties)
            return String(localized: "Your component scores are strong, but \(list) reduced your score by \(points) points.", bundle: NarrativeLanguage.bundle)
        }
        if let w = weakest, w.score < 60 {
            let name = midSentenceName(w.label)
            return String(localized: "Penalties (−\(points)) plus weak \(name) are holding your score back.", bundle: NarrativeLanguage.bundle)
        }
        return String(localized: "Good component scores, but penalties reduced your composite by \(points) points.", bundle: NarrativeLanguage.bundle)
    }

    /// The penalty names without their point values, joined for mid-sentence
    /// use: "low blood oxygen and no sleep data".
    private static func penaltyList(_ penalties: [String]) -> String {
        let names = penalties.map(displayPenalty).map { $0.components(separatedBy: " (").first ?? $0 }
        guard isEnglish else { return localeList(names) }
        return names.map { $0.prefix(1).lowercased() + $0.dropFirst() }.joined(separator: " and ")
    }

    /// A gap between factor scores and composite WITHOUT penalties happens
    /// for legacy sessions where baselines shifted since acceptance. The
    /// factor scores reflect current baselines, but the composite is the
    /// original frozen score — don't claim a penalty that doesn't exist.
    private static func baselineDriftMessage(_ breakdown: Breakdown) -> String? {
        guard breakdown.gapFromFactors > 5, breakdown.penalties.isEmpty,
              scoredFactors(breakdown).allSatisfy({ $0.score >= 60 }) else { return nil }
        return String(localized: "Your baselines have improved since this session. Today those same HRV and sleep numbers score higher, but this score reflects how you compared at the time.", bundle: NarrativeLanguage.bundle)
    }

    // MARK: - Bands

    /// The bands are `ScoreVerdict`'s, the word shown above this message:
    /// on 80/60/40 a 82 read "Good — normal training is fine" over "Go
    /// hard", and a 42 read "Low" over the middle band's message.
    private static func bandMessage(
        _ breakdown: Breakdown, weakest: Factor?, strongest: Factor?, advice: TrainingAdviceGate.Assessment?
    ) -> String {
        guard breakdown.compositeScore.isFinite else {
            return String(localized: "Your recovery score is unavailable.", bundle: NarrativeLanguage.bundle)
        }
        let shown = breakdown.compositeScore.rounded()
        if shown >= 75 { return strongBandMessage(breakdown, weakest: weakest, advice: advice) }
        if shown >= 60 { return decentBandMessage(weakest: weakest, strongest: strongest) }
        if shown >= 45 { return mediocreBandMessage(weakest: weakest) }
        return lowBandMessage(weakest: weakest)
    }

    /// Everything is strong (the Good and Excellent verdicts), and no
    /// vitals penalties applied. "Go hard" is for Excellent only, with a
    /// clear training load; a load the gate says to ease off outranks
    /// every strong-band line, because a good morning does not mean the
    /// body has absorbed the recent work.
    ///
    /// A composite ≥ 80 can be carried by sleep and vitals while HRV
    /// itself sits under baseline (seen live: HRV 71 at −19 % vs
    /// baseline, sleep 95, vitals 96 → 81, "Go hard" two lines above
    /// "Below your baseline — pay attention"). HRV is the primary signal,
    /// so neither all-clear line is given while HRV holds it back
    /// (`hrvHoldsBackTheAllClear`), and the line that says HRV is under its
    /// usual level is given only when the night's reading is below the
    /// baseline on the score's bands (`hrvBand`), as every other surface
    /// says it. Only the factors this tier actually has are named.
    private static func strongBandMessage(
        _ breakdown: Breakdown, weakest: Factor?, advice: TrainingAdviceGate.Assessment?
    ) -> String {
        let loadLevel = advice?.level
        if loadLevel == .easier {
            return String(localized: "Strong recovery, but recent training is well above your usual range — an easier session helps your body absorb the work.", bundle: NarrativeLanguage.bundle)
        }
        if advice?.reasons.contains(.trainedSinceReading) == true {
            return String(localized: "Strong recovery this morning, but training since then is still settling — let it absorb rather than adding more.", bundle: NarrativeLanguage.bundle)
        }
        if let w = weakest, w.score < 60 {
            let name = midSentenceName(w.label)
            return String(localized: "Strong overall, but \(name) is holding you back. Fix that and you're flying.", bundle: NarrativeLanguage.bundle)
        }
        guard hrvHoldsBackTheAllClear(breakdown) else { return allClearMessage(breakdown, goHardAllowed: loadLevel == .clear) }
        guard hrvBand(of: breakdown) == .below else { return allClearMessage(breakdown, goHardAllowed: false) }
        return carriersMessage(scoredFactors(breakdown).filter { $0.label != RecoveryScoreCalculator.ScoreFactor.Label.hrv })
    }

    // MARK: - HRV against the baseline

    /// The night's HRV reading against the baseline, on the score's own
    /// bands (`RecoveryScoreCalculator.hrvBaselineBand`), read from the z
    /// its HRV factor stored. The factor's score is not: resting HR, α1,
    /// CV and autonomic balance move it off the reading's band. Nil when
    /// the factor stored no z: a night with no reading or no baseline, a
    /// factor blended with the morning assessment, or one scored before
    /// factors kept their numbers.
    static func hrvBand(of breakdown: Breakdown) -> HRVBaselineBand? {
        guard let z = hrvFactor(of: breakdown)?.facts?.hrv?.z else { return nil }
        return RecoveryScoreCalculator.hrvBaselineBand(z: z)
    }

    /// Whether HRV holds a strong score back from the all-clear lines ("in
    /// a good place", "Go hard"): its reading is below the baseline
    /// (`hrvBand`), or, with no reading against a baseline to go by, its
    /// factor is under the at-baseline score. Never when HRV is the only
    /// scored factor. `allowsGoHard` follows it.
    static func hrvHoldsBackTheAllClear(_ breakdown: Breakdown) -> Bool {
        guard let hrv = hrvFactor(of: breakdown), scoredFactors(breakdown).contains(where: { $0.label != RecoveryScoreCalculator.ScoreFactor.Label.hrv }) else { return false }
        guard let band = hrvBand(of: breakdown) else { return hrv.score < RecoveryScoreCalculator.zToRecoveryScore(0) }
        return band == .below
    }

    /// The app says "Go hard" only for an Excellent score (rounded composite
    /// 90 or more) with no vitals penalty, no baseline drift (the composite
    /// at most 5 under the weighted factors), no scored factor under 60, and
    /// HRV not holding the all-clear back (`hrvHoldsBackTheAllClear`,
    /// as `message` reads it), and only when the training
    /// advice gate finds the load clear (`TrainingAdviceGate.allowsHardDay`).
    /// The daily report's top tier follows the same rule.
    static func allowsGoHard(_ breakdown: Breakdown) -> Bool {
        breakdown.compositeScore.rounded() >= 90 && !holdsBackHardDay(breakdown)
    }

    /// `allowsGoHard`'s conditions other than the score itself.
    static func holdsBackHardDay(_ breakdown: Breakdown) -> Bool {
        !breakdown.penalties.isEmpty || breakdown.gapFromFactors > 5
            || scoredFactors(breakdown).contains { $0.score < 60 }
            || hrvHoldsBackTheAllClear(breakdown)
    }

    private static func hrvFactor(of breakdown: Breakdown) -> Factor? {
        scoredFactors(breakdown).first { $0.label == RecoveryScoreCalculator.ScoreFactor.Label.hrv }
    }

    /// The factors other than HRV hold the score up while HRV is under its
    /// usual level.
    private static func carriersMessage(_ others: [Factor]) -> String {
        let carriers = sentenceCase(listPhrase(others.map { midSentenceName($0.label) }))
        guard others.count > 1 else {
            return String(localized: "\(carriers) is carrying the score while HRV sits under its usual level. A good day for normal training, not a green light to go hard.", bundle: NarrativeLanguage.bundle)
        }
        return String(localized: "\(carriers) are carrying the score while HRV sits under its usual level. A good day for normal training, not a green light to go hard.", bundle: NarrativeLanguage.bundle)
    }

    /// Every factor is strong, HRV included.
    private static func allClearMessage(_ breakdown: Breakdown, goHardAllowed: Bool) -> String {
        let scored = scoredFactors(breakdown)
        let all = listPhrase(scored.map { midSentenceName($0.label) })
        let single = scored.count <= 1
        guard breakdown.compositeScore.rounded() >= 90, goHardAllowed else {
            let subject = sentenceCase(all)
            return single
                ? String(localized: "\(subject) is in a good place. Normal training is fine.", bundle: NarrativeLanguage.bundle)
                : String(localized: "\(subject) are all in a good place. Normal training is fine.", bundle: NarrativeLanguage.bundle)
        }
        return single
            ? String(localized: "Everything is clicking — \(all) is dialed in. Go hard.", bundle: NarrativeLanguage.bundle)
            : String(localized: "Everything is clicking — \(all) are all dialed in. Go hard.", bundle: NarrativeLanguage.bundle)
    }

    /// Composite is decent but something is weak.
    ///
    /// When the weakest factor is training load, "Address that to break
    /// through" is misleading: a heavy week of training legitimately
    /// depresses TSB and the right action is to RESPECT the fatigue, not
    /// "address" it. Other factors keep the actionable wording — they ARE
    /// actionable. Current scoring builds no Training Load factor; the
    /// branch serves breakdowns archived before load left the composite,
    /// which are still decoded and shown.
    private static func decentBandMessage(weakest: Factor?, strongest: Factor?) -> String {
        guard let w = weakest, w.score < 45, let s = strongest else {
            return String(localized: "Decent recovery overall. Check the component scores — the lowest one is your bottleneck.", bundle: NarrativeLanguage.bundle)
        }
        let carrier = startName(s.label)
        if w.label == "Training Load" {
            return String(localized: "\(carrier) is carrying you, but you're carrying real training fatigue — that's expected during a build. Take it easier today and let the load come off.", bundle: NarrativeLanguage.bundle)
        }
        let drag = midSentenceName(w.label)
        return String(localized: "\(carrier) is carrying you but \(drag) is dragging the score down. Address that to break through.", bundle: NarrativeLanguage.bundle)
    }

    /// As `decentBandMessage`: the Training Load branch is for archived
    /// breakdowns scored when load was a factor.
    private static func mediocreBandMessage(weakest: Factor?) -> String {
        guard let w = weakest, w.score < 40 else {
            return String(localized: "Incomplete recovery. Multiple factors are mediocre — no single fix, focus on the weakest.", bundle: NarrativeLanguage.bundle)
        }
        if w.label == "Training Load" {
            return String(localized: "You're heavily fatigued from recent training. Today's an easy day — short walk or full rest, not intervals.", bundle: NarrativeLanguage.bundle)
        }
        let name = midSentenceName(w.label)
        return String(localized: "Your \(name) score is pulling your recovery down. That's what needs to change.", bundle: NarrativeLanguage.bundle)
    }

    private static func lowBandMessage(weakest: Factor?) -> String {
        guard let w = weakest, w.score < 30 else {
            return String(localized: "Recovery is poor across the board. Rest and recover before pushing anything.", bundle: NarrativeLanguage.bundle)
        }
        let name = startName(w.label)
        return String(localized: "\(name) is critically low and tanking your score. Prioritize that above everything.", bundle: NarrativeLanguage.bundle)
    }

    // MARK: - Factor names

    private static var isEnglish: Bool {
        NarrativeLanguage.locale.language.languageCode == .english
    }

    /// The factor's name inside a sentence: "sleep", "HRV".
    private static func midSentenceName(_ label: String) -> String {
        guard isEnglish else { return catalogName(label) }
        return label == RecoveryScoreCalculator.ScoreFactor.Label.hrv ? label : label.lowercased()
    }

    /// The factor's name opening a sentence: "Sleep", "HRV".
    private static func startName(_ label: String) -> String {
        isEnglish ? label : catalogName(label)
    }

    /// The factor's row title.
    private static func catalogName(_ label: String) -> String {
        switch label {
        case RecoveryScoreCalculator.ScoreFactor.Label.hrv: String(localized: "HRV", bundle: NarrativeLanguage.bundle)
        case RecoveryScoreCalculator.ScoreFactor.Label.sleep: String(localized: "Sleep", bundle: NarrativeLanguage.bundle)
        case RecoveryScoreCalculator.ScoreFactor.Label.vitals: String(localized: "Vitals", bundle: NarrativeLanguage.bundle)
        case "Training Load": String(localized: "Training Load", bundle: NarrativeLanguage.bundle)
        default: label
        }
    }

    /// "a", "a and b", "a, b, and c" in English; the language's own list
    /// otherwise.
    private static func listPhrase(_ items: [String]) -> String {
        guard isEnglish else { return localeList(items) }
        guard items.count > 1, let last = items.last else { return items.first ?? "" }
        let head = items.dropLast()
        return head.count == 1 ? "\(head.first ?? "") and \(last)" : head.joined(separator: ", ") + ", and \(last)"
    }

    /// "a, b and c" as `NarrativeLanguage.locale` writes a list.
    private static func localeList(_ items: [String]) -> String {
        let formatter = ListFormatter()
        formatter.locale = NarrativeLanguage.locale
        return formatter.string(from: items) ?? items.joined(separator: ", ")
    }

    private static func sentenceCase(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}

// MARK: - A reading the score left out

extension ScoreBreakdownCopy {
    /// What happened to a night's HRV reading the score left out
    /// (`HRVReadingSetAside`), in `NarrativeLanguage`: why, and what the HRV
    /// part was scored at. With a baseline the HRV part is scored at it; with
    /// none yet the score has nothing to stand in and uses the reading as
    /// recorded (`calculateWithBreakdown(useBaselineHRV:)`).
    static func setAsideSentence(_ reason: HRVReadingSetAside, baselineKnown: Bool) -> String {
        switch (reason, baselineKnown) {
        case (.tooShortOrNoisy, true):
            String(localized: "This HRV reading was too short or too noisy to trust, so the score left it out and set the HRV part at your baseline.", bundle: NarrativeLanguage.bundle)
        case (.beforeSleep, true):
            String(localized: "This HRV reading was recorded before you fell asleep, so the score left it out and set the HRV part at your baseline.", bundle: NarrativeLanguage.bundle)
        case (.tooShortOrNoisy, false):
            String(localized: "This HRV reading was too short or too noisy to trust. With no baseline yet, the score used it as recorded.", bundle: NarrativeLanguage.bundle)
        case (.beforeSleep, false):
            String(localized: "This HRV reading was recorded before you fell asleep. With no baseline yet, the score used it as recorded.", bundle: NarrativeLanguage.bundle)
        }
    }

    /// The short label a card or row shows in place of a grade for a reading
    /// the score left out.
    static var setAsideLabel: String {
        String(localized: "Not used for the score", bundle: NarrativeLanguage.bundle)
    }
}
