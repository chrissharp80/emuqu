import CryptoKit
import Foundation

/// Research-informed, calibrated recovery score calculator using ln(RMSSD) z-scores against
/// a personal baseline
///
/// Three-tier scoring based on available data (the algorithm `ScoringVersion.current` names):
/// - Tier 1 (HRV-only): ln(RMSSD) z-score → SWC band score (z = 0 → 72) + RHR, DFA α1, CV and ANS-balance adjustments
/// - Tier 2 (HRV + Sleep): Weighted composite (HRV 70 / Sleep 30) with double-penalty dampening
/// - Tier 3 (HRV + Sleep + Vitals): Weighted composite HRV 60 / Sleep 25 / Vitals 15
///
/// Comeback mode (21-day window, user-toggled in Settings → Training): on a Tier 3 day the
/// weights shift to HRV 80 / Sleep 20 / Vitals 0 so noisy temperature / breathing readings
/// don't suppress the score while the user re-stabilises after illness, injury, or a long
/// break. Tier 2 has no vitals to silence and keeps its weights. The SpO2 flag below still
/// applies in Comeback mode.
///
/// Training load (ACWR, Foster's Monotony / Strain, TRIMP, CTL/ATL/TSB) is computed and
/// surfaced on the parallel Load & Trajectory page, but does NOT feed the recovery score.
/// Two systematic reviews (Impellizzeri 2020, 2021) showed ACWR is too noisy day-to-day to
/// be a recovery signal — random chronic denominators reproduced its odds ratios. It's
/// retained as a planning lens, not a score input.
///
/// SpO2 is the one vitals signal that bypasses the weighted-factor model: any reading
/// below 95% triggers a flat -10 penalty on the composite. It is a flag rather than a
/// factor — one threshold, no baseline comparison — and the flat penalty is a deliberately
/// conservative product rule.
///
/// 95% is not a clinical safety threshold, and this must not claim it is.
/// Apple states Apple Watch blood-oxygen readings are for general fitness and wellness and
/// are not intended for medical use, and 95% is a rule of thumb that altitude, circulation
/// and measurement error all move. The penalty stands; the justification is honest.
///
/// References:
/// - Plews et al. (2013): ln(RMSSD) for monitoring training adaptation
/// - Buchheit (2014): Individual HRV response thresholds using rolling averages
/// - Kiviniemi et al. (2007): HRV-guided training optimization
/// - Altini & Plews (2021): Wearable HRV for recovery assessment
/// - Doherty / Altini (2025): SWC-band approach to vitals scoring
/// - Impellizzeri et al. (2020, 2021): ACWR critique — chronic denominator carries little signal
///
/// This file scores a night from its inputs. The result types, the caller's
/// configuration and the z-score mapping are in RecoveryScoreCalculator+ScoreBreakdown,
/// +Configuration and +ZScoreMapping; the per-tier sub-scores in +Tiers.
enum RecoveryScoreCalculator {
    // MARK: - Scoring a night

    /// The physiological readings one scoring pass works from.
    ///
    /// The four scoring entry points would otherwise each take the same ten
    /// arguments, tripping `function_parameter_count` at every one. Eight of
    /// the ten are this single group: what the night measured, what the user's
    /// baseline looks like, and how long they normally sleep. Only the training
    /// snapshot and the configuration vary between overloads, so grouping the
    /// readings leaves each entry point naming exactly what distinguishes it.
    struct ScoreInputs {
        let hrvReadiness: Double?
        let rmssd: Double?
        let meanHR: Double?
        let dfaAlpha1: Double?
        let baselineStats: BaselineTracker.RecoveryBaselineStats?
        let sleepData: SleepData?
        let vitals: RecoveryVitals?
        let typicalSleepHours: Double

        /// The same inputs with the four HRV readings replaced.
        ///
        /// The `useBaselineHRV` overload substitutes a user's baseline for a
        /// recording that was itself unusable; everything else about the night —
        /// sleep, vitals, the baseline stats — is unchanged, so this copies
        /// rather than rebuilds.
        fileprivate func substitutingHRV(_ hrv: FiniteHRVInputs) -> ScoreInputs {
            ScoreInputs(
                hrvReadiness: hrv.readiness, rmssd: hrv.rmssd, meanHR: hrv.meanHR,
                dfaAlpha1: hrv.dfaAlpha1, baselineStats: baselineStats, sleepData: sleepData,
                vitals: vitals, typicalSleepHours: typicalSleepHours
            )
        }

        /// The same inputs without the recording's own mean HR in the vitals.
        /// For a recording unusable for HRV, a resting HR copied from it is
        /// an awake heart rate, not a sleep HR; HealthKit's resting HR, when
        /// the vitals carry it instead, stays (`HRVSession.withSleepHeartRate`).
        fileprivate func droppingRecordingHeartRate() -> ScoreInputs {
            ScoreInputs(
                hrvReadiness: hrvReadiness, rmssd: rmssd, meanHR: meanHR, dfaAlpha1: dfaAlpha1,
                baselineStats: baselineStats, sleepData: sleepData,
                vitals: vitals?.droppingRestingHeartRate(copiedFrom: meanHR),
                typicalSleepHours: typicalSleepHours
            )
        }

        /// The same inputs with a sleep HR in the vitals only when it is the
        /// recording's own (`meanHR`, the strap sleep HR the acceptance and
        /// re-score swap in): a substitute is not compared with the strap's
        /// sleep-HR baseline (`RecoveryVitals.keepingOnlyStrapSleepHR`).
        fileprivate func scoringOnlyStrapSleepHR() -> ScoreInputs {
            ScoreInputs(
                hrvReadiness: hrvReadiness, rmssd: rmssd, meanHR: meanHR, dfaAlpha1: dfaAlpha1,
                baselineStats: baselineStats, sleepData: sleepData,
                vitals: vitals?.keepingOnlyStrapSleepHR(meanHR),
                typicalSleepHours: typicalSleepHours
            )
        }

        /// The same inputs with wrist temperature re-expressed as tonight's
        /// deviation from the user's own baseline — see
        /// `wristTemperatureAgainstPersonalBaseline`.
        fileprivate func scoringWristTemperatureAgainstBaseline() -> ScoreInputs {
            ScoreInputs(
                hrvReadiness: hrvReadiness, rmssd: rmssd, meanHR: meanHR, dfaAlpha1: dfaAlpha1,
                baselineStats: baselineStats, sleepData: sleepData,
                vitals: vitals.map(RecoveryScoreCalculator.wristTemperatureAgainstPersonalBaseline),
                typicalSleepHours: typicalSleepHours
            )
        }
    }

    /// Wrist temperature as the score reads it: tonight's reading minus the
    /// user's baseline from the nights before.
    ///
    /// The Help Center, the report and Flo all describe the temperature part
    /// as a deviation from the person's own baseline. The stored reading is
    /// not one: `VitalsHealthQueries` normalises HealthKit's absolute value by
    /// a population constant, so scoring it directly compared every night with
    /// 36.5 °C and a fever in a cool sleeper could still read "normal". The
    /// reading and its baseline carry the same normalisation, so their
    /// difference is the personal deviation. Without a baseline there is no
    /// personal deviation to score, and the temperature part is dropped like
    /// any other missing vitals input. The result carries a zero baseline, so
    /// applying this twice changes nothing.
    static func wristTemperatureAgainstPersonalBaseline(_ vitals: RecoveryVitals) -> RecoveryVitals {
        let deviation: Double? = if let temp = vitals.wristTemperature, let baseline = vitals.wristTemperatureBaseline {
            temp - baseline
        } else {
            nil
        }
        return RecoveryVitals(
            respiratoryRate: vitals.respiratoryRate, respiratoryRateBaseline: vitals.respiratoryRateBaseline,
            oxygenSaturation: vitals.oxygenSaturation, oxygenSaturationMin: vitals.oxygenSaturationMin,
            wristTemperature: deviation, wristTemperatureBaseline: deviation == nil ? nil : 0,
            restingHeartRate: vitals.restingHeartRate, restingHeartRateSource: vitals.restingHeartRateSource
        )
    }

    /// Calculate composite score AND return a breakdown of what contributed.
    /// Configuration is provided by the caller — no global state access.
    ///
    /// Training metrics are
    /// accepted as a parameter for API stability and so callers can keep
    /// passing the same value, but they do not contribute to the
    /// recovery score itself. Training load lives on the parallel
    /// Load & Trajectory surface, not in this composite. See the
    /// `ScoringWeights` doc-comment for the rationale (Impellizzeri 2020/
    /// 2021, Doherty/Altini 2025).
    static func calculateWithBreakdown(
        _ inputs: ScoreInputs,
        trainingMetrics: HealthKitManager.TrainingMetrics?,
        config: ScoringConfiguration,
        ansBalance: Double? = nil,
        referenceDate: Date = Date()
    ) -> ScoreOutcome {
        // Training metrics are still computed for the parallel Load &
        // Trajectory surface (see TrainingMetricsCache + TrainingDetailView)
        // but do not feed the recovery composite. _ = silences the
        // unused-warning while keeping the parameter on the public surface.
        _ = trainingMetrics
        return computeBreakdown(inputs, config: config, ansBalance: ansBalance, referenceDate: referenceDate)
    }

    /// Convenience overload using TrainingContext instead of TrainingMetrics.
    /// TrainingContext is a frozen snapshot without daily TRIMP history, so
    /// Foster's Monotony/Strain cannot be computed from it.
    /// Configuration is provided by the caller — no global state access.
    ///
    /// `trainingContext` is preserved on the signature
    /// for caller stability and for the parallel Load & Trajectory surface,
    /// but is not wired into the recovery composite — same as
    /// the TrainingMetrics overload. See `ScoringWeights` doc-comment.
    static func calculateWithBreakdown(
        _ inputs: ScoreInputs,
        trainingContext: TrainingContext?,
        config: ScoringConfiguration,
        useBaselineHRV: Bool = false,
        perceivedReadiness: Double? = nil,
        ansBalance: Double? = nil,
        referenceDate: Date = Date()
    ) -> ScoreOutcome {
        _ = trainingContext // see doc comment above
        // An unusable recording's HR is never sleep HR. The baseline stands in
        // only when there is one; with none, the recording scores as it stands.
        let night = useBaselineHRV ? inputs.droppingRecordingHeartRate() : inputs
        let standIn = useBaselineHRV ? night.baselineStats : nil
        let effective = FiniteHRVInputs(
            readiness: night.hrvReadiness, rmssd: night.rmssd, meanHR: night.meanHR, dfaAlpha1: night.dfaAlpha1
        ).substitutingBaseline(standIn)
        // ANS balance was computed from the same unusable recording, so it is
        // dropped with the recording's other session-specific modifiers.
        let pass = computeBreakdown(
            night.substitutingHRV(effective), config: config,
            ansBalance: standIn == nil ? ansBalance : nil, referenceDate: referenceDate
        )
        guard standIn != nil, let perceived = perceivedReadiness, let breakdown = pass.breakdown else { return pass }
        return blendingPerceivedReadiness(
            perceived, vitals: night.vitals,
            missingSleep: missingSleepPenaltyApplies(night, tier: breakdown.tier, config: config),
            into: breakdown
        )
    }

    /// The four HRV inputs, with non-finite values already coerced to missing.
    ///
    /// A short/degenerate reading can produce a NaN metric, most
    /// often DFA α1 on a ~5-min quick reading where there isn't enough data for
    /// the detrended-fluctuation fit. Left alone, NaN propagates through the
    /// weighted composite, and the score ring then does `Int(score)` and
    /// `.trim(CGFloat(score)/100)`, both of which HARD-CRASH on NaN (the
    /// min/max clamps downstream do NOT sanitize NaN). These inputs are already
    /// optional, so coercing a non-finite value to nil yields a finite,
    /// sensible score instead of crashing the report.
    fileprivate struct FiniteHRVInputs {
        let readiness: Double?
        let rmssd: Double?
        let meanHR: Double?
        let dfaAlpha1: Double?

        init(readiness: Double?, rmssd: Double?, meanHR: Double?, dfaAlpha1: Double?) {
            self.readiness = readiness.flatMap { $0.isFinite ? $0 : nil }
            self.rmssd = rmssd.flatMap { $0.isFinite ? $0 : nil }
            self.meanHR = meanHR.flatMap { $0.isFinite ? $0 : nil }
            self.dfaAlpha1 = dfaAlpha1.flatMap { $0.isFinite ? $0 : nil }
        }

        private init(readiness: Double?, rmssd: Double?, meanHR: Double?, dfaAlpha1: Double?, unchecked: Void) {
            self.readiness = readiness
            self.rmssd = rmssd
            self.meanHR = meanHR
            self.dfaAlpha1 = dfaAlpha1
        }

        /// When the recording itself was unusable (pre-sleep, insufficient
        /// overlap), stand in the baseline and drop the session-specific
        /// modifiers (readiness and DFA here; the caller drops ANS balance) —
        /// the HRV factor lands near the at-baseline band score (72), less any
        /// variability or staleness deduction. Nil `stats` returns the
        /// readings unchanged.
        func substitutingBaseline(_ stats: BaselineTracker.RecoveryBaselineStats?) -> FiniteHRVInputs {
            guard let stats else { return self }
            return FiniteHRVInputs(
                readiness: nil,                       // No ANS readiness from a bad recording
                rmssd: exp(stats.lnRmssdMean),        // Baseline ln(RMSSD) back to RMSSD
                meanHR: stats.meanHRBaseline,
                dfaAlpha1: nil,                       // No DFA from a bad recording
                unchecked: ()
            )
        }
    }

    /// Blends subjective readiness into the HRV factor when HRV came from the
    /// baseline: 70% baseline + 30% subjective. Sleep and vitals are untouched.
    ///
    /// Rebuilding the composite as the bare
    /// weighted factor sum would silently drop BOTH tails that
    /// `computeBreakdown` applies after weighting: the `min(100, max(0, ...))`
    /// clamp and `applyVitalsOverrides` (the flat SpO2 penalty). With an
    /// unusable recording (`useBaselineHRV`), a perceived-readiness answer and
    /// SpO2 below 95%, the score would come out 10 points higher than the model
    /// specifies — with the penalty listed in `penalties` but neither applied
    /// nor explained, because `vitalsPenaltyMessage` keys on
    /// `gapFromFactors > 1` and the rebuild makes that gap exactly zero.
    ///
    /// The recomposition tail goes through `composeFinalScore`, which is the
    /// single place either code path is allowed to turn weighted factors into a
    /// composite. The missing-sleep deduction travels with it, for the same
    /// reason: it is listed in `penalties`, so it must also be applied.
    private static func blendingPerceivedReadiness(
        _ perceived: Double,
        vitals: RecoveryVitals?,
        missingSleep: Bool,
        into breakdown: ScoreBreakdown
    ) -> ScoreOutcome {
        let updatedFactors = blendedFactors(perceived, in: breakdown)
        return outcome(
            composite: composeFinalScore(
                weightedSum: updatedFactors.reduce(0.0) { $0 + $1.contribution },
                vitals: vitals, missingSleep: missingSleep
            ),
            tier: breakdown.tier,
            factors: updatedFactors,
            penalties: breakdown.penalties,
            spo2PenaltyApplied: breakdown.spo2PenaltyApplied,
            scoredWith: breakdown.scoredWith
        )
    }

    /// The factor list with the HRV factor re-scored as 70% baseline / 30%
    /// subjective, and its impact re-banded from the blended score.
    /// `perceived` is clamped to its documented 0...1 domain first — see
    /// `subjectiveScore(from:)`.
    private static func blendedFactors(_ perceived: Double, in breakdown: ScoreBreakdown) -> [ScoreFactor] {
        let subjective = subjectiveScore(from: perceived)
        return breakdown.factors.map { factor -> ScoreFactor in
            guard factor.label == ScoreFactor.Label.hrv else { return factor }
            let note = ScoreFactorFacts.Note.hrvWithAssessment
            let blended = factor.score * ScoringWeights.PerceivedReadiness.baseline
                + subjective * ScoringWeights.PerceivedReadiness.subjective
            return ScoreFactor(
                label: factor.label,
                detail: note.text,
                score: blended,
                weight: factor.weight,
                impact: ScoreDetailBuilder.hrvImpact(blended),
                facts: ScoreFactorFacts(note: note)
            )
        }
    }

    /// Map a perceived-readiness answer (documented domain 0.0...1.0) onto the
    /// 0...100 sub-score scale.
    ///
    /// The clamp is not decoration. The UI that produces this
    /// value is bounded (`SubjectiveReadinessCard` divides a slider by 10), but
    /// `HRVSession.init(from:)` decodes it from persisted JSON and the field
    /// round-trips through CloudKit, so a malformed or future-schema record can
    /// reach here unvalidated. Without the clamp, `perceivedReadiness = 100`
    /// produced a composite of 3050.4 and `-5` produced -99.6, both of which then
    /// feed `Int(score)` and `.trim(CGFloat(score) / 100)`.
    static func subjectiveScore(from perceived: Double) -> Double {
        guard perceived.isFinite else { return ScoringBounds.neutralSubjectiveScore }
        return min(1.0, max(0.0, perceived)) * 100.0
    }

    /// Turn a weighted factor sum into the composite the user sees.
    ///
    /// Deduct the missing-sleep penalty, clamp, then apply the post-composite
    /// vitals overrides: the order `computeBreakdown` uses, in one place so
    /// the perceived-readiness path cannot diverge from it. Every deduction
    /// made here is one the breakdown's `penalties` lists, so
    /// the breakdown names each point taken off.
    ///
    /// Nil when the weighted sum is not a finite number. The clamp would
    /// otherwise turn it into a real-looking bound (`max(0, .nan)` is 0), so
    /// the night is left unscored and the cause is logged as an error.
    static func composeFinalScore(
        weightedSum: Double,
        vitals: RecoveryVitals?,
        missingSleep: Bool
    ) -> Double? {
        guard weightedSum.isFinite else {
            debugLog("[RecoveryScoreCalculator] composeFinalScore: non-finite weighted sum \(weightedSum); night not scored", level: .error)
            return nil
        }
        let deduction = missingSleep ? RecoveryScoreConstants.missingSleepPenalty : 0
        let clamped = min(ScoringBounds.maxScore, max(ScoringBounds.minScore, weightedSum - deduction))
        return VitalsScoring.applyVitalsOverrides(score: clamped, vitals: vitals)
    }

    /// The outcome of a pass whose factors are known: scored with
    /// `composite`, or not scored when `composite` is nil. A factor whose
    /// contribution is not finite is named in the log.
    private static func outcome(
        composite: Double?, tier: Int, factors: [ScoreFactor], penalties: [String], spo2PenaltyApplied: Bool,
        scoredWith: NightScoringSettings?
    ) -> ScoreOutcome {
        guard let composite else {
            let labels = factors.filter { !$0.contribution.isFinite }.map(\.label)
            debugLog("[RecoveryScoreCalculator] tier \(tier) not scored; non-finite factors: \(labels)", level: .error)
            return .notScored(NotScored(
                tier: tier, factors: factors, penalties: penalties, spo2PenaltyApplied: spo2PenaltyApplied, scoredWith: scoredWith
            ))
        }
        return .scored(ScoreBreakdown(
            compositeScore: composite, tier: tier, factors: factors,
            penalties: penalties, spo2PenaltyApplied: spo2PenaltyApplied, scoredWith: scoredWith
        ))
    }

    /// Core breakdown logic shared by both calculateWithBreakdown() overloads.
    ///
    /// Training does not contribute to the recovery composite; the vitals
    /// score is the 15% factor; comeback mode lets the tier composer apply the
    /// HRV-80 / Sleep-20 / Vitals-0 weighting when the user has flagged a
    /// return from illness or injury.
    ///
    /// Wrist temperature is scored as tonight's deviation from the user's own
    /// baseline, which is what the Help Center and the report describe; see
    /// `scoringWristTemperatureAgainstBaseline`.
    ///
    /// Age and Comeback mode are read on `referenceDate`, the night's end
    /// (`ScoringConfiguration.onNight`), and frozen on the breakdown.
    private static func computeBreakdown(
        _ rawInputs: ScoreInputs,
        config nightlessConfig: ScoringConfiguration,
        ansBalance: Double?,
        referenceDate: Date
    ) -> ScoreOutcome {
        let config = nightlessConfig.onNight(referenceDate)
        let inputs = rawInputs.scoringWristTemperatureAgainstBaseline().scoringOnlyStrapSleepHR()
        let vitalsScore = VitalsScoring.calculateVitalsScore(vitals: inputs.vitals, baselineStats: inputs.baselineStats)
        let (composite, tier, factors) = ScoreDetailBuilder.buildTierComposite(tierInputs(
            inputs, vitalsScore: vitalsScore, config: config, ansBalance: ansBalance, referenceDate: referenceDate
        ))
        let missingSleep = missingSleepPenaltyApplies(inputs, tier: tier, config: config)
        let finalComposite = composeFinalScore(weightedSum: composite, vitals: inputs.vitals, missingSleep: missingSleep)
        logScoreTriage(tier: tier, composite: finalComposite, hasHRV: inputs.rmssd != nil, hasSleep: inputs.sleepData != nil, hasVitals: vitalsScore != nil, comebackModeActive: config.isComebackModeActive)
        return outcome(
            composite: finalComposite, tier: tier, factors: factors,
            penalties: VitalsScoring.vitalsPenaltyDescriptions(inputs.vitals) + (missingSleep ? [missingSleepPenaltyDescription] : []),
            spo2PenaltyApplied: inputs.vitals?.isSpO2Concerning ?? false,
            scoredWith: config.night
        )
    }

    /// Every signal the tier ladder needs for one scoring pass.
    private static func tierInputs(
        _ inputs: ScoreInputs,
        vitalsScore: Double?,
        config: ScoringConfiguration,
        ansBalance: Double?,
        referenceDate: Date
    ) -> TierInputs {
        TierInputs(
            tier1: calculateTier1(
                rmssd: inputs.rmssd ?? 0, meanHR: inputs.meanHR, dfaAlpha1: inputs.dfaAlpha1,
                baselineStats: inputs.baselineStats, readiness: inputs.hrvReadiness,
                ansBalance: ansBalance, referenceDate: referenceDate
            ),
            sleepScore: config.enableSleepIntegration ? calculateSleepScore(sleepData: inputs.sleepData, typicalSleepHours: inputs.typicalSleepHours, userAge: config.userAge) : nil,
            vitalsScore: vitalsScore, vitals: inputs.vitals, baselineStats: inputs.baselineStats,
            hrvDetail: ScoreDetailBuilder.describeHRV(
                rmssd: inputs.rmssd, baselineStats: inputs.baselineStats, meanHR: inputs.meanHR,
                dfaAlpha1: inputs.dfaAlpha1, hrvReadiness: inputs.hrvReadiness, ansBalance: ansBalance, referenceDate: referenceDate
            ),
            sleepData: inputs.sleepData, rmssd: inputs.rmssd, typicalSleepHours: inputs.typicalSleepHours,
            comebackModeActive: config.isComebackModeActive
        )
    }

    /// Tier 1 with sleep integration on, the missing-sleep penalty on, and no
    /// sleep data: the night is scored on HRV alone, minus
    /// `missingSleepPenalty`.
    private static func missingSleepPenaltyApplies(_ inputs: ScoreInputs, tier: Int, config: ScoringConfiguration) -> Bool {
        tier == 1 && config.enableSleepIntegration && config.penalizeMissingSleep && inputs.sleepData == nil
    }

    /// Listed with the penalties so the breakdown explains the points
    /// `composeFinalScore` takes off when sleep data is missing. In
    /// `NarrativeLanguage`.
    static var missingSleepPenaltyDescription: String { ScoreBreakdownCopy.missingSleepPenalty }

    /// Logs which inputs the composite saw, so a "score seems wrong" can be
    /// triaged: whether sleep was missing, and what each factor received.
    ///
    /// Gated to DEBUG. The dashboard re-evaluates `body` many
    /// times during a normal launch and each fires this log; Release builds
    /// don't need the per-render echo.
    ///
    /// Training is not part of the composite, so
    /// the line reports the active tier, vitals presence, and Comeback-mode
    /// status.
    private static func logScoreTriage(
        tier: Int,
        composite: Double?,
        hasHRV: Bool,
        hasSleep: Bool,
        hasVitals: Bool,
        comebackModeActive: Bool
    ) {
        #if DEBUG
        debugLog(
            "[Score] tier=\(tier) composite=\(composite.map { "\($0)" } ?? "not scored") hasHRV=\(hasHRV) hasSleep=\(hasSleep) hasVitals=\(hasVitals) comeback=\(comebackModeActive)",
            level: .info
        )
        #endif
    }
}
