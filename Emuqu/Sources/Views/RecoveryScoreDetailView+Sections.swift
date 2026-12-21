import Charts
import SwiftUI

// The hero, factor and explanation sections of the recovery-score detail screen.

extension RecoveryScoreDetailView {
    // MARK: - Hero

    var heroSection: some View {
        VStack(spacing: 12) {
            heroRing
            heroVerdictText
        }
        .frame(maxWidth: .infinity)
    }

    private var heroRing: some View {
        ScoreRing(state: heroRingState, size: .card)
            .frame(width: 140, height: 140)
    }

    /// The score, or "Score unavailable" when the stored score is not a
    /// finite number (`ScoreVerdict.shownScore`).
    private var heroRingState: ScoreRing.DisplayState {
        guard let score = ScoreVerdict.shownScore(compositeScore) else {
            return .error(message: String(localized: "Score unavailable", bundle: LanguageManager.appBundle))
        }
        return .default(score: score, verdict: verdict)
    }

    /// The verdict word is left out when there is no score to name.
    private var heroVerdictText: some View {
        VStack(spacing: 4) {
            if ScoreVerdict.shownScore(compositeScore) != nil {
                Text(verbatim: verdict.localizedWord)
                    .font(.system(size: dt22, weight: .semibold))
                    .foregroundStyle(verdict.textColor)
            }
            if let deltaText {
                Text(verbatim: deltaText)
                    .font(.system(size: dt14))
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    // MARK: - Trend comparison

    /// The "Trend Analysis" comparison card (current
    /// vs recent-average vs personal baseline for RMSSD / RHR / Stress /
    /// Readiness). Fed from this view's `result` + `recentSessions`.
    @ViewBuilder
    var trendComparisonSection: some View {
        if recentSessions.count >= 2 {
            TrendComparisonCard(
                result: result, session: session, recentSessions: recentSessions, baselineStats: baselineStats,
                hrvReplacedByBaseline: hrvReplacedByBaseline
            )
        }
    }

    // MARK: - What this means

    var whatThisMeansSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "What this means", bundle: LanguageManager.appBundle))
            NarrativeCard(text: ScoreBreakdownCopy.message(for: breakdown, advice: adviceLoad), accent: verdict.color)
        }
    }

    // MARK: - Most Likely Explanations

    var mostLikelyExplanationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Most likely explanations", bundle: LanguageManager.appBundle))
            explanationCards
        }
    }

    private var explanationCards: some View {
        VStack(spacing: 8) {
            ForEach(Array(buildExplanations().enumerated()), id: \.offset) { idx, item in
                explanationCard(index: idx + 1, title: item.title, body: item.body, badge: item.badge, badgeColor: item.badgeColor)
            }
        }
    }

    struct Explanation {
        let title: String
        let body: String
        let badge: String
        let badgeColor: Color
    }

    func buildExplanations() -> [Explanation] {
        let out = [hrvExplanation(), sleepExplanation(), vitalsExplanation()].compactMap { $0 }
        return Array(out.prefix(3))
    }

    /// A reading the score replaced with the baseline is not graded: the
    /// card says what happened to it. Otherwise above, within or below is
    /// the score's own band (`hrvBand`); the percent quoted is against the
    /// GEOMETRIC baseline exp(mean) (percent-of-ln is meaningless).
    func hrvExplanation() -> Explanation? {
        if let reason = hrvReplacedByBaseline { return RecoveryDetailCopy.replacedByBaselineExplanation(reason) }
        guard let pct = hrvPercentVsBaseline, let band = hrvBand else { return nil }
        let rmssd = Int(result.timeDomain.rmssd.rounded())
        switch band {
        case .above: return hrvAboveBaseline(rmssd: rmssd, pct: pct)
        case .below: return hrvBelowBaseline(rmssd: rmssd, pct: pct)
        case .within: return hrvWithinBaseline(rmssd: rmssd)
        }
    }

    /// Why the score replaced this night's HRV reading with the baseline;
    /// nil when it scored the reading (`HRVReadingSetAside.replacedByBaseline`).
    var hrvReplacedByBaseline: HRVReadingSetAside? {
        HRVReadingSetAside.replacedByBaseline(session.hrvDataQuality, baselineKnown: baselineStats != nil)
    }

    /// Today's HRV against the baseline on the score's own bands. Nil when
    /// the score replaced the reading, so nothing grades a value it did not
    /// use. Shared by the explanation and the action list, so they can never
    /// disagree with the score about whether HRV is "below baseline".
    var hrvBand: HRVBaselineBand? {
        guard hrvReplacedByBaseline == nil else { return nil }
        return RecoveryScoreCalculator.hrvBaselineBand(rmssd: result.timeDomain.rmssd, stats: baselineStats)
    }

    /// Today's RMSSD against the GEOMETRIC baseline exp(mean), in percent,
    /// for the explanation, the finding and the delta badge. Nil when the
    /// score replaced the reading.
    var hrvPercentVsBaseline: Double? {
        guard hrvReplacedByBaseline == nil, let mean = baselineStats?.lnRmssdMean, mean > 0 else { return nil }
        let baseline = exp(mean)
        return ((result.timeDomain.rmssd - baseline) / baseline) * 100
    }

    func hrvWithinBaseline(rmssd: Int) -> Explanation {
        Explanation(
            title: String(localized: "Within your usual range", bundle: LanguageManager.appBundle),
            body: String(format: String(localized: "Today's HRV (%dms) is in your usual band. Body is in a normal recovery window.", bundle: LanguageManager.appBundle), rmssd),
            badge: String(localized: "Stable", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongGood
        )
    }

    func hrvAboveBaseline(rmssd: Int, pct: Double) -> Explanation {
        Explanation(
            title: String(localized: "Above your baseline", bundle: LanguageManager.appBundle),
            body: String(format: String(localized: "Today's HRV (%dms) is %.0f%% above your average. Your body is well-recovered.", bundle: LanguageManager.appBundle), rmssd, pct),
            badge: String(localized: "Excellent", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongOptimal
        )
    }

    func hrvBelowBaseline(rmssd: Int, pct: Double) -> Explanation {
        Explanation(
            title: String(localized: "Below your baseline", bundle: LanguageManager.appBundle),
            // `pct` is negative here; the sentence already says "below".
            body: String(format: String(localized: "Today's HRV (%dms) is %.0f%% below your average. Recovery is reduced.", bundle: LanguageManager.appBundle), rmssd, abs(pct)),
            badge: String(localized: "Pay attention", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    /// Locale-aware h/m abbreviations. Nil when the night's efficiency was
    /// not measured, since every explanation here is graded on it.
    func sleepExplanation() -> Explanation? {
        guard let sleep = session.sleepSnapshot, sleep.nightSleepMinutes > 0,
              let efficiency = sleep.measuredSleepEfficiency else { return nil }
        let dur = LocalizedDuration.hoursMinutes(minutes: sleep.nightSleepMinutes)
        let pct = Int(efficiency.rounded())
        if efficiency >= 95 {
            return Explanation(
                title: String(localized: "Excellent sleep quality", bundle: LanguageManager.appBundle),
                body: String(localized: "\(dur) at \(pct)% efficiency — minimal awakenings let your nervous system fully restore.", bundle: LanguageManager.appBundle),
                badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
                badgeColor: AppTheme.wongOptimal
            )
        }
        if efficiency >= 85 { return solidSleepExplanation(dur: dur, pct: pct) }
        return disruptedSleepExplanation(dur: dur, pct: pct)
    }

    func solidSleepExplanation(dur: String, pct: Int) -> Explanation {
        Explanation(
            title: String(localized: "Solid sleep", bundle: LanguageManager.appBundle),
            body: String(localized: "\(dur) at \(pct)% efficiency — enough to support recovery.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongGood
        )
    }

    /// `RecoveryVitals.status` looks at breathing, temperature and SpO₂ only,
    /// so on its own it would let "All vitals at baseline … resting heart rate
    /// … within your usual range" sit under a key finding of "Sleep HR 69 bpm
    /// (+13 vs baseline)". The HR comparison the score itself uses — the strap's
    /// analysis-window mean HR (`result.timeDomain.meanHR`, the same signal
    /// `meanHRBaseline` is built from) against `meanHRBaseline`, in SD
    /// units — gates that wording.
    func sleepHRAboveBaselineExplanation() -> Explanation? {
        guard let baseline = baselineStats?.meanHRBaseline, baseline > 0,
              let sd = baselineStats?.meanHRSD, sd > 0 else { return nil }
        let delta = result.timeDomain.meanHR - baseline
        guard delta >= max(sd, 3) else { return nil }
        return Explanation(
            title: String(localized: "Sleep heart rate above baseline", bundle: LanguageManager.appBundle),
            body: String(format: RecoveryDetailCopy.sleepHRAboveBaselineFormat(effectiveVitals), Int(result.timeDomain.meanHR.rounded()), Int(delta.rounded())),
            badge: String(localized: "Pay attention", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    func disruptedSleepExplanation(dur: String, pct: Int) -> Explanation {
        Explanation(
            title: String(localized: "Disrupted sleep", bundle: LanguageManager.appBundle),
            body: String(localized: "\(dur) at \(pct)% efficiency. Awakenings are pulling efficiency down — try to get to bed earlier tonight.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Pulling score down", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    /// "Within your usual range" is said only of vitals that were compared
    /// (`everyMeasuredVitalCompared`); with nothing to compare against, no
    /// card. Low SpO₂ alone is a low value, not one above baseline.
    func vitalsExplanation() -> Explanation? {
        guard let v = effectiveVitals, !v.isEmpty else { return nil }
        if v.status == .normal, let hr = sleepHRAboveBaselineExplanation() { return hr }
        if v.status == .elevated, !v.isRespiratoryElevated, !v.isTemperatureElevated {
            return RecoveryDetailCopy.lowSpO2Explanation
        }
        switch v.status {
        case .normal:
            guard everyMeasuredVitalCompared(v) else { return nil }
            return RecoveryDetailCopy.normalVitalsExplanation(effectiveVitals)
        case .elevated, .warning:
            return Explanation(
                title: String(localized: "Vitals above baseline", bundle: LanguageManager.appBundle),
                body: String(localized: "One or more of your overnight vitals are above your usual range. Common causes are hard training, alcohol, a warm room, dehydration or stress, and sometimes the start of an illness — worth noting.", bundle: LanguageManager.appBundle),
                badge: v.status == .warning ? String(localized: "Pay attention", bundle: LanguageManager.appBundle) : String(localized: "Watch", bundle: LanguageManager.appBundle),
                badgeColor: v.status == .warning ? AppTheme.wongAttention : AppTheme.wongCaution
            )
        }
    }

    /// Breathing and temperature are compared only with a baseline; sleep
    /// HR only with `meanHRBaseline` and its SD (as in
    /// `sleepHRAboveBaselineExplanation`); SpO₂ always, against its floor.
    private func everyMeasuredVitalCompared(_ v: RecoveryVitals) -> Bool {
        let hrBaselineKnown = (baselineStats?.meanHRBaseline ?? 0) > 0 && (baselineStats?.meanHRSD ?? 0) > 0
        return (v.restingHeartRate == nil || hrBaselineKnown)
            && (v.respiratoryRate == nil || v.respiratoryDeviation != nil)
            && (v.wristTemperature == nil || v.wristTemperatureDeviation != nil)
    }

    func explanationCard(index: Int, title: String, body: String, badge: String, badgeColor: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(index).")
                .font(.system(size: dt17, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.textTertiary)
                .frame(width: 22, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                explanationHeader(title: title, badge: badge, badgeColor: badgeColor)
                Text(verbatim: body)
                    .font(.system(size: dt13))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.cardBackground)
        )
    }

    func explanationHeader(title: String, badge: String, badgeColor: Color) -> some View {
        HStack {
            Text(verbatim: title)
                .font(.system(size: dt15, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(verbatim: badge)
                .font(.system(size: dt11, weight: .semibold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(badgeColor.opacity(0.15)))
        }
    }

    // MARK: - Score breakdown

    var scoreBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Score breakdown", bundle: LanguageManager.appBundle))
            breakdownRows
            breakdownFootnote
            scoringProvenance
        }
    }

    /// Which algorithm produced this score, and how much of it is calibrated
    /// rather than validated.
    ///
    /// Two of the conditions for keeping unvalidated scoring heuristics in
    /// place rather than removing them are about this view. The unvalidated
    /// status has to be
    /// visible WHEREVER the composite is explained — not only on the
    /// methodology page a reader may never open — and a historical record has
    /// to show the version that produced it rather than being read as though
    /// today's algorithm made it.
    ///
    /// A score decoded from before versioning existed reads `unversioned`,
    /// which is the honest answer: the archive cannot tell v1 from v2.
    @ViewBuilder
    private var scoringProvenance: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(scoringVersionLine)
            Text(String(localized: "The inputs are research-informed; the weights and bands are calibrated, not outcome-validated. Tap How Emuqu Scores Recovery for which is which.", bundle: LanguageManager.appBundle))
        }
        .font(.system(size: dt12))
        .foregroundStyle(AppTheme.textTertiary)
        .padding(.top, 6)
    }

    /// A frozen score with no stored breakdown has no recorded version: the
    /// breakdown shown is today's recompute, whose version is not the one
    /// that produced the score.
    private var scoringVersionLine: String {
        let versionRecorded = session.recoveryScore == nil || session.scoreBreakdown != nil
        guard versionRecorded, breakdown.scoringVersion != ScoringVersion.unversioned else {
            return String(localized: "Scored before score versions were recorded", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Scored by \(breakdown.scoringVersion)", bundle: LanguageManager.appBundle)
    }

    private var breakdownRows: some View {
        VStack(spacing: 8) {
            ForEach(breakdown.factors) { factor in
                breakdownRow(factor: factor)
            }
        }
    }

    /// The weights come from this score's own factors (they differ by tier),
    /// so the footnote can't contradict the rows above it.
    private var breakdownFootnote: some View {
        let weights = breakdown.factors
            .map { "\(RecoveryDetailCopy.factorName($0.label)) \(Int(($0.weight * 100).rounded()))%" }
            .joined(separator: ", ")
        let prose = String(localized: "HRV is your core recovery signal. Sleep is the lever you can move tonight. Vitals add overnight heart rate, breathing rate and temperature, which can shift on nights when HRV does not.", bundle: LanguageManager.appBundle)
        return Text(String(localized: "Weights for this score: \(weights).", bundle: LanguageManager.appBundle) + " " + prose)
            .font(.system(size: dt12))
            .foregroundStyle(AppTheme.textTertiary)
            .padding(.top, 4)
    }

    func breakdownRow(factor: RecoveryScoreCalculator.ScoreFactor) -> some View {
        let isExpanded = expandedFactor == factor.label
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                expandedFactor = isExpanded ? nil : factor.label
            }
        } label: {
            breakdownRowLabel(factor: factor, isExpanded: isExpanded)
        }
        .buttonStyle(.plain)
    }

    func breakdownRowLabel(factor: RecoveryScoreCalculator.ScoreFactor, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            breakdownHeader(factor: factor, color: factorColor(factor))
            breakdownBar(factor: factor, color: factorColor(factor))
            if isExpanded {
                // Written now from the factor's facts, so it follows the app
                // language and temperature unit rather than the night's.
                Text(verbatim: factor.displayDetail(temperatureUnit: settingsManager.settings.temperatureUnit))
                    .font(.system(size: dt13))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AppTheme.cardBackground)
        )
    }

    func breakdownHeader(factor: RecoveryScoreCalculator.ScoreFactor, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: RecoveryDetailCopy.factorName(factor.label))
                .font(.system(size: dt15, weight: .semibold))
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
            Text(verbatim: ScoreVerdict.shownScore(factor.score).map { "\($0)" } ?? "—")
                .font(.system(size: dt17, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
            Text(verbatim: "× \(Int((factor.weight * 100).rounded()))%")
                .font(.system(size: dt12))
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    func breakdownBar(factor: RecoveryScoreCalculator.ScoreFactor, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(AppTheme.textTertiary.opacity(0.15))
                    .frame(height: 6)
                RoundedRectangle(cornerRadius: 4)
                    .fill(color)
                    .frame(width: geo.size.width * (factor.score / 100), height: 6)
            }
        }
        .frame(height: 6)
    }

    func factorColor(_ factor: RecoveryScoreCalculator.ScoreFactor) -> Color {
        switch factor.score {
        case 80...:  AppTheme.wongOptimal
        case 60..<80: AppTheme.wongGood
        case 45..<60: AppTheme.wongCaution
        default:      AppTheme.wongAttention
        }
    }

    // MARK: - SpO2 penalty

    @ViewBuilder
    var spo2PenaltyBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(AppTheme.wongAttention)
            Text(RecoveryDetailCopy.spo2PenaltyText(points: spo2Penalty.points, value: spo2Penalty.value))
                .font(.system(size: dt13))
                .foregroundStyle(AppTheme.textPrimary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.wongAttention.opacity(0.1))
        )
    }

    // MARK: - Key findings

    var keyFindingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Key findings", bundle: LanguageManager.appBundle))
            keyFindingsList
        }
    }

    private var keyFindingsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(buildKeyFindings().prefix(4)), id: \.self) { finding in
                keyFindingRow(finding)
            }
        }
    }

    private func keyFindingRow(_ finding: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(AppTheme.wongGood).frame(width: 6, height: 6).padding(.top, 7)
            Text(verbatim: finding)
                .font(.system(size: dt14))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func buildKeyFindings() -> [String] {
        [hrvFinding(), sleepHRFinding(), sleepEfficiencyFinding(), stressFinding(), dfaFinding()]
            .compactMap { $0 }
    }

    /// Deviation vs the GEOMETRIC baseline exp(mean) so the percent
    /// matches the score (percent-of-ln is meaningless). A reading the score
    /// replaced with the baseline is named as not used, with no percent.
    func hrvFinding() -> String {
        if hrvReplacedByBaseline != nil {
            return String(localized: "HRV \(rmssdText), not used for the score", bundle: LanguageManager.appBundle)
        }
        guard let pct = hrvPercentVsBaseline else {
            return String(localized: "HRV \(rmssdText)", bundle: LanguageManager.appBundle)
        }
        let sign = pct >= 0 ? "+" : ""
        return String(localized: "HRV \(rmssdText), \(sign)\(Int(pct.rounded()))% vs your average", bundle: LanguageManager.appBundle)
    }

    /// Nil without a strap heart rate (`strapSleepHR`), never "Sleep HR 0 bpm".
    func sleepHRFinding() -> String? {
        guard let meanHR = baselineStats?.meanHRBaseline, meanHR > 0, let sleepHR = strapSleepHR else { return nil }
        let delta = sleepHR - meanHR
        let bpm = Int(sleepHR.rounded())
        guard abs(delta) >= 1 else {
            return String(localized: "Sleep HR \(bpm) bpm (at baseline)", bundle: LanguageManager.appBundle)
        }
        let sign = delta >= 0 ? "+" : ""
        return String(localized: "Sleep HR \(bpm) bpm (\(sign)\(Int(delta.rounded())) vs baseline)", bundle: LanguageManager.appBundle)
    }

    /// Nil when the night's efficiency was not measured.
    func sleepEfficiencyFinding() -> String? {
        guard let sleep = session.sleepSnapshot, sleep.nightSleepMinutes > 0,
              let efficiency = sleep.measuredSleepEfficiency else { return nil }
        let duration = LocalizedDuration.hoursMinutes(minutes: sleep.nightSleepMinutes)
        return String(localized: "Sleep efficiency \(Int(efficiency.rounded()))% across \(duration)", bundle: LanguageManager.appBundle)
    }

    /// Bands follow `HRVThresholds` (Baevsky SI) — the app's own scale — and
    /// the words do not claim a state: calling anything under 100 "very
    /// relaxed" labels an SI of 89 sitting 77 % above the user's own average
    /// very relaxed on the same screen that flags it in red.
    func stressFinding() -> String? {
        guard let stress = result.ansMetrics?.stressIndex, stress > 0 else { return nil }
        let band = stress < HRVThresholds.stressIndexVeryLow
            ? String(localized: "very low", bundle: LanguageManager.appBundle)
            : stress < HRVThresholds.stressIndexLow
            ? String(localized: "low", bundle: LanguageManager.appBundle)
            : stress < HRVThresholds.stressIndexNormal
            ? String(localized: "normal", bundle: LanguageManager.appBundle)
            : stress < HRVThresholds.stressIndexElevated
            ? String(localized: "elevated", bundle: LanguageManager.appBundle)
            : String(localized: "high", bundle: LanguageManager.appBundle)
        return String(localized: "Stress index \(Int(stress.rounded())) — \(band) band", bundle: LanguageManager.appBundle)
    }

    func dfaFinding() -> String? {
        guard let dfa = result.nonlinear.dfaAlpha1, dfa >= 0.75, dfa <= 1.0 else { return nil }
        return String(localized: "DFA α1 was within the app's reference range (0.75–1.0)", bundle: LanguageManager.appBundle)
    }

    // MARK: - What to do

    var whatToDoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "What to do today", bundle: LanguageManager.appBundle))
            actionList
        }
    }

    private var actionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(buildActions().prefix(3)), id: \.self) { action in
                actionRow(action)
            }
        }
    }

    private func actionRow(_ action: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.forward")
                .font(.system(size: dt12, weight: .semibold))
                .foregroundStyle(AppTheme.wongOptimal)
                .padding(.top, 5)
            Text(verbatim: action)
                .font(.system(size: dt14))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The shared advice gate's read of the load, so the actions and the
    /// message above them weigh recovery and load as Morning Results does.
    var adviceLoad: TrainingAdviceGate.Assessment {
        TrainingAdviceGate.assess(adviceGateLoad)
    }

    /// The load `adviceLoad` assesses.
    var adviceGateLoad: TrainingAdviceGate.Load? {
        .about(session, live: liveLoad)
    }

    /// Whether this score may be told to train hard, as the Dashboard decides it.
    var hardDayAllowed: Bool {
        TrainingAdviceGate.allowsHardDay(recoveryScore: compositeScore, breakdown: breakdown, load: adviceGateLoad)
    }

    func buildActions() -> [String] {
        let load = adviceLoad
        switch verdict {
        case .excellent:
            guard hardDayAllowed else { return goodDayActions(load: load) }
            return [
                String(localized: "This is a great day to push yourself — your recovery is strong.", bundle: LanguageManager.appBundle),
                String(localized: "If you've got a key session planned, today is the day for it.", bundle: LanguageManager.appBundle),
                String(localized: "Hydrate and fuel well to back up the work.", bundle: LanguageManager.appBundle)
            ]
        case .good:
            return goodDayActions(load: load)
        case .fair, .payAttention, .low, .veryLow:
            return backOffActions()
        }
    }

    /// `.good` composite (or an excellent one the load holds back), but HRV
    /// may still be under baseline — the score's own band (`hrvBand`), as
    /// `hrvExplanation` reads it for "Below your baseline", and never from a
    /// reading the score replaced with the baseline. Handing out "the green
    /// light is there" beside that explanation is a contradiction visible on
    /// one screen; so is handing it out while the load gate says to ease off,
    /// or on a Good score under the well-recovered line the gate asks of a
    /// hard day (`TrainingAdviceGate.allowsPush`).
    ///
    /// With training since the reading still settling, the advice is to let
    /// it absorb, with no lead about a session still to come.
    func goodDayActions(load: TrainingAdviceGate.Assessment) -> [String] {
        let bundle = LanguageManager.appBundle
        let sleep = String(localized: "Keep nightly sleep on schedule; don't waste a good day with a bad night.", bundle: bundle)
        let reason = load.reasonLine(bundle: bundle)
        if load.level != .easier, load.reasons.contains(.trainedSinceReading) { return [reason, sleep].compactMap { $0 } }
        let lead = load.level == .easier
            ? String(localized: "Easy aerobic work is the safe bet today.", bundle: bundle)
            : String(localized: "Normal training is on the table — listen to how the warm-up feels.", bundle: bundle)
        return [lead, goodDayCaveat ?? reason ?? greenLight, sleep].compactMap { $0 }
    }

    private var goodDayCaveat: String? {
        guard hrvBand == .below else { return nil }
        return String(localized: "HRV is under your baseline today, so keep intensity moderate and let tomorrow's reading confirm the trend.", bundle: LanguageManager.appBundle)
    }

    /// For a Good score at or over the well-recovered line.
    private var greenLight: String? {
        guard verdict == .good, TrainingAdviceGate.allowsPush(recoveryScore: compositeScore, load: adviceGateLoad) else { return nil }
        return String(localized: "If you wanted a hard session, the green light is there.", bundle: LanguageManager.appBundle)
    }

    /// Fair and below — progressively firmer advice to ease up.
    func backOffActions() -> [String] {
        switch verdict {
        case .fair:
            return [
                String(localized: "Listen to the second half of the workout, not the first.", bundle: LanguageManager.appBundle),
                String(localized: "Easy aerobic work is the safe bet today.", bundle: LanguageManager.appBundle),
                String(localized: "Get to bed earlier — sleep is the lever you can move tonight.", bundle: LanguageManager.appBundle)
            ]
        case .payAttention:
            return [
                String(localized: "Easy day or full rest — your body is asking for it.", bundle: LanguageManager.appBundle),
                String(localized: "Watch caffeine, alcohol, and stress today; they all compound.", bundle: LanguageManager.appBundle),
                String(localized: "Earlier bedtime tonight helps tomorrow's reading recover.", bundle: LanguageManager.appBundle)
            ]
        default:
            return [
                String(localized: "Take a rest day. Skip intensity.", bundle: LanguageManager.appBundle),
                String(localized: "Hydrate, eat enough, and get to bed early.", bundle: LanguageManager.appBundle),
                String(localized: "If this persists 2+ days, consider what's accumulating — load, illness, life stress.", bundle: LanguageManager.appBundle)
            ]
        }
    }
}

// MARK: - Copy helpers

/// Wording the detail screen picks from its inputs. Nothing here reads view
/// state.
@MainActor
enum RecoveryDetailCopy {
    /// The stored source tag (`DataSourceSummary.source`), not display text.
    static func dataSourceLabel(_ source: DataSource?) -> String {
        switch source {
        case .streaming?: String(localized: "Streaming", bundle: LanguageManager.appBundle)
        case .internal?: String(localized: "Strap recording", bundle: LanguageManager.appBundle)
        case .composite?: String(localized: "Merged", bundle: LanguageManager.appBundle)
        // Not shown raw: the tag is internal English text.
        case nil: String(localized: "Unknown", bundle: LanguageManager.appBundle)
        }
    }

    /// `ScoreDetailBuilder` labels factors with fixed English identifiers;
    /// these are their catalog names.
    static func factorName(_ label: String) -> String {
        switch label {
        case "HRV": String(localized: "HRV", bundle: LanguageManager.appBundle)
        case "Sleep": String(localized: "Sleep", bundle: LanguageManager.appBundle)
        case "Vitals": String(localized: "Vitals", bundle: LanguageManager.appBundle)
        case "Training Load": String(localized: "Training Load", bundle: LanguageManager.appBundle)
        default: label
        }
    }

    /// Names breathing and temperature as in range only when both were
    /// measured; the strap's heart rate alone makes the vitals non-empty.
    static func sleepHRAboveBaselineFormat(_ vitals: RecoveryVitals?) -> String {
        guard let v = vitals, v.respiratoryRate != nil, v.wristTemperature != nil else {
            return String(localized: "Overnight heart rate averaged %d bpm, %d above your usual.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Overnight heart rate averaged %d bpm, %d above your usual. Breathing and temperature are in range, so this is the one vital out of line tonight.", bundle: LanguageManager.appBundle)
    }

    /// The HRV card for a reading the score replaced with the baseline: what
    /// happened to it and why, and no grade.
    static func replacedByBaselineExplanation(_ reason: HRVReadingSetAside) -> RecoveryScoreDetailView.Explanation {
        RecoveryScoreDetailView.Explanation(
            title: String(localized: "HRV reading not used", bundle: LanguageManager.appBundle),
            body: ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true),
            badge: String(localized: "Scored at baseline", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.textSecondary
        )
    }

    /// SpO₂ below its floor with breathing and temperature in range: a low
    /// reading, so not the "above your usual range" card.
    static var lowSpO2Explanation: RecoveryScoreDetailView.Explanation {
        RecoveryScoreDetailView.Explanation(
            title: String(localized: "Blood Oxygen (SpO₂)", bundle: LanguageManager.appBundle),
            body: String(localized: "Vitals penalties are deducted after the weighted composite. Elevated respiratory rate, temperature, or low SpO₂ signal physiological stress that may not yet appear in HRV.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Watch", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongCaution
        )
    }

    /// With neither breathing rate nor temperature measured, only the strap's
    /// heart rate was compared among the vitals, and the card says so, naming
    /// the vitals that were missing so it does not read as if HRV went
    /// unmeasured.
    static func normalVitalsExplanation(_ vitals: RecoveryVitals?) -> RecoveryScoreDetailView.Explanation {
        guard let v = vitals, v.respiratoryRate == nil, v.wristTemperature == nil else {
            return RecoveryScoreDetailView.Explanation(
                title: String(localized: "All vitals at baseline", bundle: LanguageManager.appBundle),
                // Not a list: naming every vital claimed temperatures nobody measured.
                body: String(localized: "Every vital measured last night is within your usual range. No systemic stress flagged.", bundle: LanguageManager.appBundle),
                badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
                badgeColor: AppTheme.wongOptimal
            )
        }
        return RecoveryScoreDetailView.Explanation(
            title: String(localized: "Sleep heart rate at baseline", bundle: LanguageManager.appBundle),
            body: String(localized: "Sleep heart rate is within your usual range. Breathing rate and wrist temperature come from Apple Health and weren't recorded last night, so heart rate was the only vital compared.", bundle: LanguageManager.appBundle),
            badge: String(localized: "Contributing factor", bundle: LanguageManager.appBundle),
            badgeColor: AppTheme.wongOptimal
        )
    }

    /// The value clause is left out when no SpO₂ reading is in hand, rather
    /// than reading "averaged 0%". The value is the night's average
    /// (`oxygenSaturation`), the reading the penalty is judged on
    /// (`RecoveryVitals.isSpO2Concerning`), so it is worded as one and not
    /// as the lowest reading.
    static func spo2PenaltyText(points: Int, value: Double?) -> String {
        guard let value else {
            return String(localized: "−\(points) penalty: low SpO₂.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "−\(points) penalty: SpO₂ averaged \(Int(value.rounded()))%.", bundle: LanguageManager.appBundle)
    }

    /// The method a stored result was selected by: from its stored
    /// `windowSelection`, else from the English line older results carry
    /// (`WindowSelectionReasonText.method`). Nil for the default
    /// organized-recovery selection.
    static func storedWindowMethod(_ selection: WindowSelection?, reason: String?) -> WindowSelectionMethod? {
        guard let selection, selection.isKnown else { return WindowSelectionReasonText.method(reason) }
        return selection.windowMethod
    }

    /// The window picker's starting segment: Best Recovery for the default
    /// selection; nil for any other method, whose window no segment names,
    /// so every segment is a tap that re-analyses.
    static func initialSegment(for selection: WindowSelection?, reason: String?) -> RecoveryWindowSegment? {
        storedWindowMethod(selection, reason: reason) == nil ? .bestRecovery : nil
    }
}
