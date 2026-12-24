import Foundation

/// The recovery report's methodology page as text: how each number in the
/// report was produced, written so a reader or an AI tool given only the PDF
/// can interpret the report. Pure: the page is drawn from these sections by
/// `ReportMethodologyPageRenderer`.
enum RecoveryReportMethodology {
    struct MethodologySection: Equatable {
        let sectionHeading: String
        let sectionLines: [String]
    }

    /// What the page reads from the report's inputs.
    struct MethodologyInputs {
        let breakdown: RecoveryScoreCalculator.ScoreBreakdown?
        let loadAdvice: TrainingAdviceGate.Assessment
        let windowReason: String?
        let windowRMSSD: Double?
        let distribution: OvernightHRVDistribution?
        let baseline: BaselineTracker.RecoveryBaselineStats?
        /// The sleep target in Settings now, in hours.
        let sleepTargetHours: Double
    }

    static let methodologyURL = "https://github.com/chrissharp80/emuqu/blob/main/docs/whitepapers/01-overnight-recovery-measurement.md"
    static let registerURL = "https://github.com/chrissharp80/emuqu/blob/main/Tools/science_register/register.json"
    static let manualURL = "https://github.com/chrissharp80/emuqu/blob/main/docs/USERS_MANUAL.md"

    static func title() -> String {
        String(localized: "How This Report Was Calculated", bundle: LanguageManager.appBundle)
    }

    static func sections(_ inputs: MethodologyInputs) -> [MethodologySection] {
        [
            scores(inputs.breakdown),
            tier(inputs.breakdown),
            sleepLength(targetHours: inputs.sleepTargetHours),
            trainingAdvice(inputs.loadAdvice),
            analysisWindow(inputs.windowReason),
            distribution(inputs.distribution, windowRMSSD: inputs.windowRMSSD),
            baseline(inputs.baseline, hrv: hrvFacts(inputs.breakdown)),
            evidence(),
            documentation()
        ]
    }

    // MARK: - Scores

    static func scores(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown?) -> MethodologySection {
        let b = LanguageManager.appBundle
        var lines = versionLines(breakdown)
        lines.append(String(localized: "Recovery Score (0–100): the night's composite of HRV, sleep and vitals, each compared with your own baseline.", bundle: b))
        lines.append(String(localized: "HRV Readiness (1–10): starts at a neutral 5 and rewards being near your own norm (RMSSD near its usual level, DFA α1 in its resting band, PNS/SNS balance).", bundle: b))
        lines.append(String(localized: "Recent hard training can raise it, since lower HRV is expected then, and a night well above your usual HRV can still score low.", bundle: b))
        lines.append(String(localized: "Training Readiness (1–10): not in this report. Shown in the app and the daily report, it starts from the Recovery Score and takes off training done after the morning reading.", bundle: b))
        return MethodologySection(sectionHeading: String(localized: "Scores", bundle: b), sectionLines: lines)
    }

    /// The version the night was scored with, and the build's own when the
    /// two differ.
    static func versionLines(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown?) -> [String] {
        let b = LanguageManager.appBundle
        let scoredWith = breakdown?.scoringVersion ?? ScoringVersion.current
        var lines = [String(localized: "Scoring algorithm: \(scoredWith).", bundle: b)]
        if scoredWith != ScoringVersion.current {
            lines.append(String(localized: "This build's algorithm is \(ScoringVersion.current); the night keeps the one it was scored with.", bundle: b))
        }
        return lines
    }

    // MARK: - Tier

    static func tier(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown?) -> MethodologySection {
        let b = LanguageManager.appBundle
        var lines: [String] = []
        if let breakdown {
            lines.append(String(localized: "This night: Tier \(breakdown.tier). The tier says which inputs were available, not how well you recovered.", bundle: b))
        }
        lines.append(String(localized: "Tier 1: HRV only.", bundle: b))
        lines.append(String(localized: "Tier 2: HRV and sleep, weighted \(weightPercent(ScoringWeights.Tier2.hrvNormal))/\(weightPercent(ScoringWeights.Tier2.sleepNormal)), or \(weightPercent(ScoringWeights.Tier2.hrvDampened))/\(weightPercent(ScoringWeights.Tier2.sleepDampened)) when HRV is more than 1 SD below baseline and sleep scores under 50.", bundle: b))
        lines.append(String(localized: "Tier 3: HRV, sleep and vitals, weighted \(weightPercent(ScoringWeights.Tier3.hrv))/\(weightPercent(ScoringWeights.Tier3.sleep))/\(weightPercent(ScoringWeights.Tier3.vitals)), or \(weightPercent(ScoringWeights.Comeback.hrv))/\(weightPercent(ScoringWeights.Comeback.sleep))/\(weightPercent(ScoringWeights.Comeback.vitals)) for the \(ComebackMode.durationDays) days after Comeback mode is turned on.", bundle: b))
        lines.append(String(localized: "Low blood oxygen — 10 points come off the score when your average SpO₂ over the 24 hours before the recording ends is below 95%", bundle: b))
        return MethodologySection(sectionHeading: String(localized: "Scoring Tier", bundle: b), sectionLines: lines)
    }

    // MARK: - Sleep length

    static func sleepLength(targetHours: Double) -> MethodologySection {
        let b = LanguageManager.appBundle
        let weights = SleepScienceAnalyzer.EnhancedScoreWeights.self
        let target = number(targetHours, digits: 1)
        let threshold = weightPercent(weights.durationDebtRatioThreshold)
        let cap = number(weights.durationDebtCeilingAtThreshold, digits: 0)
        let floor = number(weights.durationDebtCeilingFloor, digits: 0)
        return MethodologySection(sectionHeading: String(localized: "Sleep Length", bundle: b), sectionLines: [
            String(localized: "Sleep length is scored against the sleep target in Settings, \(target) h now, counting a qualifying daytime nap. A night is scored with the target set when it was scored.", bundle: b),
            String(localized: "Below \(threshold)% of the target the sleep score is capped: at most \(cap) at \(threshold)%, falling to \(floor) with no sleep. A low target makes short nights cost less.", bundle: b)
        ])
    }

    // MARK: - Training advice

    static func trainingAdvice(_ advice: TrainingAdviceGate.Assessment) -> MethodologySection {
        let b = LanguageManager.appBundle
        let ctl = number(RecoveryScoreConstants.Readiness.ctlThreshold, digits: 1)
        let tsb = number(TrainingAdviceGate.heavyFatigueTSB, digits: 0)
        let score = number(HRVThresholds.scoreWellRecovered, digits: 0)
        var lines = [
            String(localized: "The Recovery Score says how recovered you are. The advice also reads your training load, which describes the past weeks, so a high score can come with advice to train easier.", bundle: b),
            String(localized: "An acute:chronic load ratio above 1.5 (counted once chronic load reaches \(ctl)) or a load balance below \(tsb) asks for an easier session. A ratio of 1.3–1.5, unusually same-y training or training since the reading rules out a hard day.", bundle: b),
            String(localized: "A hard day also needs a score of \(score) or more with no deduction, no factor under 60 and HRV not below its usual level.", bundle: b),
            String(localized: "This night: \(levelText(advice.level)).", bundle: b)
        ]
        if let reason = advice.reasonLine(bundle: b) { lines.append(reason) }
        return MethodologySection(sectionHeading: String(localized: "Training Advice", bundle: b), sectionLines: lines)
    }

    static func levelText(_ level: TrainingAdviceGate.LoadLevel) -> String {
        let b = LanguageManager.appBundle
        switch level {
        case .clear: return String(localized: "nothing in the training load holds a hard day back", bundle: b)
        case .holdPush: return String(localized: "normal training, but no hard day", bundle: b)
        case .easier: return String(localized: "an easier session", bundle: b)
        }
    }

    // MARK: - Analysis window

    static func analysisWindow(_ reason: String?) -> MethodologySection {
        let b = LanguageManager.appBundle
        var lines: [String] = []
        if let reason { lines.append(String(localized: "Selected: \(reason).", bundle: b)) }
        let window = WindowSelector.RecoveryWindow.self
        let cv = number(window.unstableCVThreshold * 100, digits: 0)
        let alphaLow = number(window.optimalAlpha1Range.lowerBound, digits: 2)
        let alphaHigh = number(window.optimalAlpha1Range.upperBound, digits: 2)
        lines.append(String(localized: "Search: windows within 30–70% of the sleep period. A window counts as organized when DFA α1 is \(alphaLow)–\(alphaHigh) and heart-rate CV is under \(cv)%. Among organized windows, the one with the highest HRV-only recovery score against your baseline is chosen, or the highest RMSSD before a baseline exists. With none organized, the highest-RMSSD window is used. These selection rules are the app's own heuristics.", bundle: b))
        lines.append(String(localized: "Your baseline is built from each night's analysis window, so the score compares this window with your usual windows, like with like. The window's RMSSD is usually above the night's typical level; the distribution below shows by how much.", bundle: b))
        return MethodologySection(sectionHeading: String(localized: "Analysis Window", bundle: b), sectionLines: lines)
    }

    // MARK: - Overnight distribution

    static func distribution(_ distribution: OvernightHRVDistribution?, windowRMSSD: Double?) -> MethodologySection {
        let b = LanguageManager.appBundle
        let heading = String(localized: "Overnight HRV Distribution", bundle: b)
        guard let distribution else {
            return MethodologySection(sectionHeading: heading, sectionLines: [String(localized: "Not available: the night has too little beat-by-beat data across the sleep period.", bundle: b)])
        }
        var lines = [String(localized: "RMSSD over \(distribution.rmssdWindowCount) windows of \(OvernightPeakHRV.windowBeats) beats, one every \(OvernightPeakHRV.stepBeats) beats across the sleep period: median \(number(distribution.medianRMSSD, digits: 1)) ms, middle half \(number(distribution.lowerQuartileRMSSD, digits: 1))–\(number(distribution.upperQuartileRMSSD, digits: 1)) ms, highest \(number(distribution.highestRMSSD, digits: 1)) ms.", bundle: b)]
        if let windowRMSSD {
            lines.append(String(localized: "The selected window's RMSSD (\(number(windowRMSSD, digits: 1)) ms) is above \(distribution.percentOfWindowsBelow(windowRMSSD))% of them. It is measured over a window of a different length, so read the comparison as approximate.", bundle: b))
        }
        return MethodologySection(sectionHeading: heading, sectionLines: lines)
    }

    // MARK: - Baseline

    static func baseline(_ stats: BaselineTracker.RecoveryBaselineStats?, hrv: ScoreFactorFacts.HRV?) -> MethodologySection {
        let b = LanguageManager.appBundle
        let heading = String(localized: "Personal Baseline", bundle: b)
        let stages = String(localized: "Stages: scored on general HRV ranges for the first 3 nights, against your own baseline from night 4, provisional from night 14, full from night 28.", bundle: b)
        guard let stats else {
            return MethodologySection(sectionHeading: heading, sectionLines: [String(localized: "No personal baseline yet: this night was scored on general HRV ranges.", bundle: b), stages])
        }
        var lines = [
            String(localized: "\(stats.daysInWindow) nights in the baseline (it uses up to the last \(BaselineTracker.recoveryWindowNights)). Stage: \(stageLabel(nights: stats.daysInWindow)).", bundle: b),
            stages,
            String(localized: "ln(RMSSD) mean \(number(stats.lnRmssdMean, digits: 3)), SD \(number(stats.lnRmssdSD, digits: 3)) (widened for small samples and floored), so geometric mean \(number(exp(stats.lnRmssdMean), digits: 1)) ms.", bundle: b)
        ]
        if let hrv {
            lines.append(String(localized: "This night's RMSSD \(number(hrv.rmssd, digits: 1)) ms is z = \(signed(hrv.z)) against it.", bundle: b))
        }
        return MethodologySection(sectionHeading: heading, sectionLines: lines)
    }

    /// The baseline stage as the score card's confidence pip names it.
    static func stageLabel(nights: Int) -> String {
        let b = LanguageManager.appBundle
        switch ScoreAppearancePolicy.stage(baselineNights: nights) {
        case .building: return String(localized: "Building baseline (\(nights)/14)", bundle: b)
        case .provisional: return String(localized: "Provisional baseline (\(nights)/28)", bundle: b)
        case .full: return String(localized: "Full algorithm", bundle: b)
        }
    }

    // MARK: - Evidence and documentation

    static func evidence() -> MethodologySection {
        let b = LanguageManager.appBundle
        var lines = [String(localized: "Each rule behind this report has a status in the app's science register:", bundle: b)]
        lines += [ReportEvidenceStatus.validated, .supportedTransfer, .awaitingValidation].map(\.definition)
        lines += ReportEvidenceRegister.recoveryReport.map { "\($0.id): \($0.status.rawValue)" }
        return MethodologySection(sectionHeading: String(localized: "Evidence Status", bundle: b), sectionLines: lines)
    }

    static func documentation() -> MethodologySection {
        let b = LanguageManager.appBundle
        return MethodologySection(sectionHeading: String(localized: "Documentation", bundle: b), sectionLines: [
            String(localized: "Methodology: \(methodologyURL)", bundle: b),
            String(localized: "Science register: \(registerURL)", bundle: b),
            String(localized: "User's manual: \(manualURL)", bundle: b)
        ])
    }

    // MARK: - Formatting

    static func hrvFacts(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown?) -> ScoreFactorFacts.HRV? {
        breakdown?.factors.first { $0.label == RecoveryScoreCalculator.ScoreFactor.Label.hrv }?.facts?.hrv
    }

    private static func weightPercent(_ weight: Double) -> Int {
        Int((weight * 100).rounded())
    }

    private static func number(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: LanguageManager.appLocale, value)
    }

    private static func signed(_ value: Double) -> String {
        String(format: "%+.2f", locale: LanguageManager.appLocale, value)
    }
}
