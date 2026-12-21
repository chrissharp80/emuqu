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
enum RecoveryScoreCalculator {
    // MARK: - Score Breakdown

    /// Describes one factor contributing to the composite recovery score
    struct ScoreFactor: Identifiable, Codable {
        let id: UUID
        let label: String
        let detail: String
        let score: Double // 0-100 sub-score
        let weight: Double // 0-1 weight in composite
        let impact: Impact
        /// The numbers `detail` quotes, so the line can be shown in the app
        /// language and temperature unit of the moment
        /// (`displayDetail(temperatureUnit:)`). `detail` keeps the line as
        /// written at scoring time, for older builds and for factors scored
        /// before these were stored. Absent on those factors.
        let facts: ScoreFactorFacts?

        /// The fixed English identifiers `label` holds. Scoring matches on
        /// them (the perceived-readiness blend, the vitals refresh) and copy
        /// translates them, so the writer and every reader use one spelling.
        enum Label {
            static let hrv = "HRV"
            static let sleep = "Sleep"
            static let vitals = "Vitals"
        }

        enum Impact: String, Codable {
            case positive, neutral, negative

            /// An impact a newer build added reads as `.neutral` instead of
            /// failing the breakdown and the session holding it. The session
            /// then reads as newer than this build
            /// (`HRVSession.sourceSchemaVersion`), so the archive refuses a
            /// re-save that would write `.neutral` over it.
            init(from decoder: Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                self = Impact(rawValue: raw) ?? .neutral
            }
        }

        init(
            label: String, detail: String, score: Double, weight: Double, impact: Impact,
            facts: ScoreFactorFacts? = nil
        ) {
            id = Self.identity(for: label)
            self.label = label
            self.detail = detail
            self.score = score
            self.weight = weight
            self.impact = impact
            self.facts = facts
        }

        /// Weighted contribution to the composite
        var contribution: Double {
            score * weight
        }

        /// The factor's identity, derived from its label.
        ///
        /// A fresh `UUID()` per initialiser would make the same factor a
        /// different element on every rebuild: SwiftUI would see the breakdown
        /// list replaced rather than updated, and two breakdowns of identical
        /// numbers would never compare equal. The label is what identifies a
        /// factor — there is one HRV row, one Sleep row, one Vitals row.
        ///
        /// It is a `UUID`, and encoded, so archived sessions with clock-based
        /// identities still decode.
        static func identity(for label: String) -> UUID {
            var bytes = Array(SHA256.hash(data: Data(label.utf8)).prefix(16))
            // Name-based from a SHA-256 digest of the label, with the version-5
            // and RFC 4122 variant bits set so the value is a well-formed UUID.
            // Standard v5 hashes a namespace with SHA-1; stored breakdowns carry
            // these values, so the digest stays SHA-256.
            bytes[6] = (bytes[6] & 0x0F) | 0x50
            bytes[8] = (bytes[8] & 0x3F) | 0x80
            return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        }
    }

    /// Full breakdown of how the composite score was computed
    struct ScoreBreakdown: Codable {
        let compositeScore: Double
        let tier: Int // 1, 2, or 3
        let factors: [ScoreFactor]
        /// One line per deduction, in the language the night was scored in.
        /// Shown through `displayPenalties`, which re-words each line in the
        /// app language.
        let penalties: [String]

        /// Whether the composite carries the flat SpO₂ deduction. Stored rather
        /// than read off `penalties`, whose text is in the scoring language.
        let spo2PenaltyApplied: Bool

        /// Which scoring algorithm produced `compositeScore`.
        ///
        /// Defaults to `ScoringVersion.current` when constructed and to
        /// `ScoringVersion.unversioned` when decoded from a record written
        /// before this field existed — see `ScoringVersion` for why those two
        /// defaults differ, and why that difference is the point.
        var scoringVersion: String = ScoringVersion.current

        /// How far a display-time refresh moved the factors' weighted sum
        /// after the composite was frozen (`VitalsScoring.breakdownRefreshingVitalsFactor`).
        /// Not stored: it exists only on the refreshed copy, so the gap
        /// between factors and composite stays the one scoring produced.
        var refreshedFactorShift: Double = 0

        private enum CodingKeys: String, CodingKey {
            case compositeScore, tier, factors, penalties, spo2PenaltyApplied, scoringVersion
        }

        /// `spo2PenaltyApplied` left nil is read from `penalties` as records
        /// scored before the flag existed wrote them: in English.
        init(compositeScore: Double, tier: Int, factors: [ScoreFactor], penalties: [String],
             spo2PenaltyApplied: Bool? = nil, scoringVersion: String = ScoringVersion.current) {
            self.compositeScore = compositeScore
            self.tier = tier
            self.factors = factors
            self.penalties = penalties
            self.spo2PenaltyApplied = spo2PenaltyApplied ?? ScoreBreakdownCopy.listsEnglishSpO2Penalty(penalties)
            self.scoringVersion = scoringVersion
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            compositeScore = try c.decode(Double.self, forKey: .compositeScore)
            tier = try c.decode(Int.self, forKey: .tier)
            factors = try c.decode([ScoreFactor].self, forKey: .factors)
            penalties = try c.decode([String].self, forKey: .penalties)
            spo2PenaltyApplied = try c.decodeIfPresent(Bool.self, forKey: .spo2PenaltyApplied)
                ?? ScoreBreakdownCopy.listsEnglishSpO2Penalty(penalties)
            // Absent on records written before the stamp existed. Those scores
            // could be v1 or v2 and the archive cannot tell, so they are
            // labelled unknown rather than assumed current.
            scoringVersion = try c.decodeIfPresent(String.self, forKey: .scoringVersion)
                ?? ScoringVersion.unversioned
        }

        /// Factor-aware advice that calls out what's dragging the score and
        /// what's carrying it, in `NarrativeLanguage`. Computed when read, so
        /// it follows the app language rather than the language of the night.
        var message: String { ScoreBreakdownCopy.message(for: self) }

        /// `penalties` for display, in the app language whichever shipped
        /// language each line was stored in.
        var displayPenalties: [String] { penalties.map(ScoreBreakdownCopy.displayPenalty) }

        /// The gap between the weighted factor average and the composite. A
        /// positive gap means something outside the factors pulled the score down.
        /// A refreshed factor's shift is taken back out: the composite was not
        /// rescored, so the refresh is not a gap (a penalty, or baselines that
        /// moved since the night).
        var gapFromFactors: Double {
            factors.reduce(0.0) { $0 + $1.contribution } - refreshedFactorShift - compositeScore
        }
    }

    // MARK: - Configuration (injected by caller, not read from global state)

    /// Settings the calculator needs from the caller. Built at the boundary
    /// (View / ViewModel / RRCollector) from SettingsManager — never accessed here.
    struct ScoringConfiguration {
        let enableTrainingLoadIntegration: Bool
        let isOnTrainingBreak: Bool
        let enableSleepIntegration: Bool
        let penalizeMissingSleep: Bool
        let userAge: Int?
        /// When true, the recovery score uses the
        /// Comeback weighting (HRV 80% / Sleep 20% / Vitals 0%) instead of
        /// the standard 60/25/15. Vitals are still computed and surfaced
        /// for the breakdown — they just don't contribute weight, because
        /// a returning user's RR/RHR/temp can stay noisy for weeks after
        /// illness or injury and shouldn't penalise the score.
        let isComebackModeActive: Bool

        /// Build from the current user settings — single source of truth so every
        /// call site doesn't have to repeat the field mapping.
        init(from settings: UserSettings) {
            enableTrainingLoadIntegration = settings.enableTrainingLoadIntegration
            isOnTrainingBreak = settings.isOnTrainingBreak
            enableSleepIntegration = settings.enableSleepIntegration
            penalizeMissingSleep = settings.penalizeMissingSleep
            userAge = settings.age
            isComebackModeActive = settings.isComebackModeActive
        }

        /// Memberwise initializer (for tests and custom configurations)
        init(
            enableTrainingLoadIntegration: Bool,
            isOnTrainingBreak: Bool,
            enableSleepIntegration: Bool,
            penalizeMissingSleep: Bool,
            userAge: Int?,
            isComebackModeActive: Bool = false
        ) {
            self.enableTrainingLoadIntegration = enableTrainingLoadIntegration
            self.isOnTrainingBreak = isOnTrainingBreak
            self.enableSleepIntegration = enableSleepIntegration
            self.penalizeMissingSleep = penalizeMissingSleep
            self.userAge = userAge
            self.isComebackModeActive = isComebackModeActive
        }
    }

    // MARK: - Z-Score Mapping

    /// Map z-score to 0–100 via the normal CDF (percentile of your own data).
    /// z = 0 → 50 (your average), z = +1 → 84 (84th percentile), z = −1 → 16
    /// This is the mathematically correct interpretation of a z-score:
    /// it tells you what fraction of your own readings you're above.
    /// NOTE: Not used for recovery scoring — see zToRecoveryScore.
    static func zToPercentileScore(_ z: Double) -> Double {
        guard !z.isNaN else {
            debugLog("[RecoveryScoreCalculator] zToPercentileScore: NaN z mapped to the neutral midpoint", level: .error)
            return ScoringBounds.neutralScore
        }
        let clamped = max(-3.0, min(3.0, z))
        return 0.5 * (1.0 + erf(clamped / sqrt(2.0))) * 100.0
    }

    /// Scoring parameters live in a versioned
    /// value type so (a) the bands aren't a magic literal buried inside a
    /// function, (b) tests / diagnostics can capture *which* parameter set
    /// produced a given score, and (c) future tuning passes can ship a `.v2`
    /// without rewriting the function — the only place the live params are
    /// referenced is `defaultScoringParameters`.
    struct ScoringParameters: Equatable {
        /// Stable identifier for the parameter snapshot. Bump when bands
        /// change. It is not stored on a score: a stored breakdown carries
        /// `ScoringVersion.current`, which names the band table it was scored
        /// with, so re-binding `defaultScoringParameters` bumps that too.
        let version: String
        /// Piecewise-linear breakpoints for `zToRecoveryScore`. Must be
        /// monotonically increasing in `z` and produce a valid 0–100 range
        /// at the endpoints (callers clamp anyway, but the contract is the
        /// expected shape).
        let zScoreBands: [(z: Double, score: Double)]

        static func == (lhs: ScoringParameters, rhs: ScoringParameters) -> Bool {
            lhs.version == rhs.version
                && lhs.zScoreBands.count == rhs.zScoreBands.count
                && zip(lhs.zScoreBands, rhs.zScoreBands).allSatisfy { $0.z == $1.z && $0.score == $1.score }
        }

        /// The invariant the doc comment above states, made checkable.
        ///
        /// "Must be monotonically increasing in `z`" needs enforcing,
        /// not just documenting: a non-monotonic table makes
        /// `zToRecoveryScore`'s interpolation factor negative or unbounded, and
        /// the function relies on its caller to clamp. Asserted by
        /// `ScoringCharacterizationTests.testShippedScoringParametersAreMonotonicAndInRange`
        /// for every parameter set the app can bind to. A test-side check by
        /// design: the band tables are compile-time constants, so the test
        /// run is where a bad table is caught, before it ships.
        var isMonotonicInZ: Bool {
            zip(zScoreBands, zScoreBands.dropFirst()).allSatisfy { $0.z < $1.z }
        }

        /// Endpoints must land inside the 0...100 range the rest of the model
        /// assumes, so a band table can never widen the score range by itself.
        var hasScoresInRange: Bool {
            zScoreBands.allSatisfy { $0.score >= ScoringBounds.minScore && $0.score <= ScoringBounds.maxScore }
        }
    }

    /// Calibrated so an average day (z≈0, decent sleep, balanced training)
    /// lands in the mid-70s. Genuinely good days reach the 80s, excellent
    /// days the high 80s / low 90s. Mapping z=0 to 80 would compress the
    /// upper range and put average-day composites at 80+.
    static let scoringParametersV1 = ScoringParameters(
        version: "v1.2026-05-01",
        zScoreBands: [
            (-3.0, 5.0),
            (-1.5, 25.0),
            (-0.5, 58.0),
            (0.0, 72.0),
            (0.5, 80.0),
            (1.5, 90.0)
        ]
    )

    /// SWC deadband. The v1 bands are piecewise-
    /// linear straight through z=0 with NO flat region, so within-noise
    /// variation (e.g. a z=-0.5 night that is *not* a real change per the
    /// Plews/Buchheit Smallest-Worthwhile-Change framework this calculator
    /// cites) drops the base score ~14 points (72 → 58) — a swing the
    /// physiology does not support. The SWC framework treats ln(RMSSD)
    /// within ±0.5 SD of the rolling mean as "stable / no change"; only
    /// deviations beyond ~0.75 SD are actionable. v2 therefore:
    ///   • flattens the band z ∈ [-0.5, +0.5] at the neutral 72 (no change),
    ///   • starts the meaningful drop below -0.75 SD (z=-0.75 → 64),
    ///   • keeps the steep below-baseline slope and the above-baseline
    ///     plateau (above baseline is ambiguous per the references).
    /// Endpoints (z=-3 → 5, z=1.5 → 90) are unchanged so the dynamic range
    /// and asymmetry the rest of the model assumes are preserved. Monotonic
    /// and clamped 0–100 by `zToRecoveryScore`.
    /// Smallest Worthwhile Change = 0.5·SD of rolling ln(RMSSD) — Plews et al.
    /// 2013; Buchheit, Front Physiol 2014;5:73.
    static let scoringParametersV2 = ScoringParameters(
        version: "v2.2026-06-22",
        zScoreBands: [
            (-3.0, 5.0),
            (-1.5, 25.0),
            (-0.75, 64.0),
            (-0.5, 72.0),
            (0.5, 72.0),
            (1.5, 90.0)
        ]
    )

    /// The parameter set the live app uses. Single-source-of-truth pointer
    /// — re-bind to `scoringParametersV2` (etc.) in the same release that
    /// rolls out a band tweak.
    static let defaultScoringParameters: ScoringParameters = scoringParametersV2

    /// Map z-score to 0–100 recovery score using SWC band model (Plews/Buchheit).
    ///
    /// Based on the Smallest Worthwhile Change framework: HRV at your personal
    /// baseline indicates good recovery, not mediocre. Above-baseline readings
    /// are ambiguous (parasympathetic rebound, possible overtraining) and plateau
    /// rather than continuing to climb. Below-baseline drops steeply because
    /// under-recovery is actionable.
    ///
    /// Default `parameters` is the live `defaultScoringParameters` (the v2
    /// bands). Tests and diagnostics can
    /// pass an alternate parameter set to verify a future re-tune.
    ///
    /// References:
    /// - Plews et al. (2013) SWC = ±0.5 SD of rolling ln(RMSSD) mean
    /// - Buchheit (2014) stability within SWC is the training goal
    /// - HRV4Training normal-range model (deviations outside range trigger concern)
    /// - Circulation (2001) non-monotonic HRV–parasympathetic relationship
    static func zToRecoveryScore(_ z: Double, parameters: ScoringParameters = defaultScoringParameters) -> Double {
        let bands = parameters.zScoreBands

        guard let lowest = bands.first, let highest = bands.last else { return ScoringBounds.neutralScore }
        // A non-finite z fails BOTH endpoint guards and every
        // `z <= hi.z` band test, so control would fall through to
        // `return highest.score`: NaN mapped to the MAXIMUM recovery score.
        // `FiniteHRVInputs` keeps NaN off the production path, but this function
        // is `internal static` and the failure direction was the wrong one.
        // "We do not know" degrades to the midpoint, never to "excellent".
        // NaN only: +/-infinity IS a well-ordered value ("infinitely above /
        // below baseline") and the endpoint guards below give it the honest
        // answer. NaN has no ordering, which is exactly why it fell through.
        guard !z.isNaN else {
            debugLog("[RecoveryScoreCalculator] zToRecoveryScore: NaN z mapped to the neutral midpoint", level: .error)
            return ScoringBounds.neutralScore
        }
        if z <= lowest.z { return lowest.score }
        if z >= highest.z { return highest.score }
        return interpolate(z, in: bands) ?? highest.score
    }

    /// Linear interpolation between the two bands that bracket `z`.
    /// Nil only when no band brackets it, which the endpoint guards above
    /// already exclude.
    private static func interpolate(_ z: Double, in bands: [(z: Double, score: Double)]) -> Double? {
        // The endpoint guards in the caller imply a non-empty band table,
        // but this must not trap if a future table is ever empty.
        for i in 0 ..< max(0, bands.count - 1) where z <= bands[i + 1].z {
            let lo = bands[i]
            let hi = bands[i + 1]
            let t = (z - lo.z) / (hi.z - lo.z)
            return lo.score + t * (hi.score - lo.score)
        }
        return nil
    }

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
            spo2PenaltyApplied: breakdown.spo2PenaltyApplied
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
    /// `SessionMetadata.init(from:)` decodes it from persisted JSON and the field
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
        composite: Double?, tier: Int, factors: [ScoreFactor], penalties: [String], spo2PenaltyApplied: Bool
    ) -> ScoreOutcome {
        guard let composite else {
            let labels = factors.filter { !$0.contribution.isFinite }.map(\.label)
            debugLog("[RecoveryScoreCalculator] tier \(tier) not scored; non-finite factors: \(labels)", level: .error)
            return .notScored(NotScored(
                tier: tier, factors: factors, penalties: penalties, spo2PenaltyApplied: spo2PenaltyApplied
            ))
        }
        return .scored(ScoreBreakdown(
            compositeScore: composite, tier: tier, factors: factors,
            penalties: penalties, spo2PenaltyApplied: spo2PenaltyApplied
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
    private static func computeBreakdown(
        _ rawInputs: ScoreInputs,
        config: ScoringConfiguration,
        ansBalance: Double?,
        referenceDate: Date
    ) -> ScoreOutcome {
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
            spo2PenaltyApplied: inputs.vitals?.isSpO2Concerning ?? false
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
