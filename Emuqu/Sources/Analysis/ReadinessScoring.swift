import Foundation

// MARK: - Training Readiness

/// Training readiness: the morning recovery score less the pull of
/// training since the reading, and the label/message pair the UI shows for it.
enum ReadinessScoring {
    // MARK: - Training Readiness

    /// A recent workout's TRIMP and elapsed time for acute fatigue decay.
    struct WorkoutLoad {
        let hoursAgo: Double
        let trimp: Double
    }

    /// Training readiness: the morning recovery score, less the pull of
    /// training done since that reading.
    ///
    /// ## Model
    ///
    /// The morning recovery score is the measurement: last night's HRV,
    /// resting HR, sleep and vitals against the user's own baseline. Every
    /// HRV-guided training trial makes the day's hard-or-easy call from that
    /// measurement against the person's own range, and none takes recent
    /// training load as an input to the call (Kiviniemi 2007, 2010;
    /// Vesterinen 2016; Javaloyes 2019; Nuuttila 2022). Training before the
    /// reading is already in it; a load model on top would count it twice.
    ///
    /// Training after the reading is not in it yet. It pulls readiness down
    /// from the morning score through the acute-fatigue term:
    ///
    ///   acuteFatigue = Σ TRIMP_i × 0.30 × exp(-hoursAgo_i / 24)
    ///
    /// τ = 24 h follows the cardiac autonomic recovery timecourse: complete
    /// recovery takes up to 24 h after low-intensity exercise, 24-48 h after
    /// threshold-intensity and at least 48 h after high-intensity exercise
    /// (Stanley et al. 2013). The term runs only when the caller passes
    /// per-workout loads (`LiveReadiness` passes the workouts since the
    /// morning reading's day began). Without them the flat same-day term
    /// `todayTrimp × 0.35` applies instead.
    ///
    /// The pull is that acute load read through the capacity map against the
    /// fitness base, `100 − map(acuteFatigue / max(CTL, 100/7))`:
    ///   ratio 0.0  → no pull
    ///   ratio 0.8  → 15 points
    ///   ratio 1.0  → 30 points
    ///   ratio 1.3  → 50 points
    ///   ratio 1.5  → 70 points
    ///   ratio 2.0+ → 90 points
    /// so the same session costs a trained user less than a beginner. At the
    /// CTL floor a same-day workout costs about 0.39 points per TSS.
    ///
    /// The next morning's reading replaces the anchor, and the training of
    /// the day before is then read through the body's own measurement.
    ///
    /// The 7-day ATL, the 42-day CTL and their ratio do not move the number.
    /// ATL's 7-day constant is a performance-model convention (TrainingPeaks)
    /// whose fitted fatigue constants are imprecise (19 days, 95% CI 6-32,
    /// in elite swimmers; Hellard et al. 2006); it held readiness down for a week
    /// after a training block while the morning HRV read fully recovered.
    /// The ratio stays on screen as context through `TrainingAdviceGate`
    /// and the load surfaces, as Polar's cardio load status sits beside its
    /// Nightly Recharge and Oura's Cardio Effort beside its Readiness.
    ///
    /// References:
    /// - Kiviniemi et al. (2007): Endurance training guided individually by daily HRV. Eur J Appl Physiol.
    /// - Vesterinen et al. (2016): Individual endurance training prescription with HRV. Med Sci Sports Exerc.
    /// - Nuuttila et al. (2022): Individualized endurance training based on recovery and training status. Med Sci Sports Exerc.
    /// - Stanley et al. (2013): Cardiac parasympathetic reactivation following exercise. Sports Med.
    /// - Hellard et al. (2006): Assessing the limitations of the Banister model in monitoring training. J Sports Sci.
    ///
    /// - Parameters:
    ///   - recoveryScore: Morning recovery score (0-100), the anchor.
    ///   - todayTrimp: Today's accumulated load, read only when
    ///     `recentWorkoutLoads` is nil or empty.
    ///   - ctl: Chronic Training Load (42-day EWMA): the fitness base the
    ///     acute load is read against.
    ///   - recentWorkoutLoads: Workouts since the morning reading's day
    ///     began, with hours-ago and load.
    /// - Returns: Training readiness score 0-100. A non-finite result (a NaN
    ///   or infinite input) degrades to the midpoint, the same fallback
    ///   `tenScaleClamped` uses, never to 100.
    static func calculateReadiness(
        recoveryScore: Double,
        todayTrimp: Double,
        ctl: Double,
        recentWorkoutLoads: [WorkoutLoad]? = nil
    ) -> Double {
        let acuteFatigue = computeAcuteFatigue(todayTrimp: todayTrimp, recentWorkoutLoads: recentWorkoutLoads)
        let readiness = recoveryScore - trainingPenalty(ctl: ctl, acuteFatigue: acuteFatigue)
        // `min(100, .nan)` is 100, so a NaN must be caught before the clamp.
        guard readiness.isFinite else {
            debugLog("[ReadinessScoring] calculateReadiness: non-finite readiness mapped to the midpoint", level: .error)
            return 50
        }
        return max(0, min(100, readiness))
    }

    // MARK: - Readiness Helpers

    /// Compute acute fatigue from recent workouts or today's TRIMP fallback:
    /// the raw load from `rawAcuteFatigue`, scaled.
    private static func computeAcuteFatigue(
        todayTrimp: Double,
        recentWorkoutLoads: [WorkoutLoad]?
    ) -> Double {
        let raw = rawAcuteFatigue(todayTrimp: todayTrimp, recentWorkoutLoads: recentWorkoutLoads)
        if let loads = recentWorkoutLoads, !loads.isEmpty {
            return raw * RecoveryScoreConstants.Readiness.acuteFatigueCoefficient
        }
        return raw * RecoveryScoreConstants.Readiness.acuteFatigueFallbackCoefficient
    }

    /// The unscaled acute-fatigue load: the 24h-decayed TRIMP sum of
    /// `recentWorkoutLoads`, or `todayTrimp` when there are none. The panel
    /// shows it as the load still pulling on the user.
    static func rawAcuteFatigue(todayTrimp: Double, recentWorkoutLoads: [WorkoutLoad]?) -> Double {
        guard let loads = recentWorkoutLoads, !loads.isEmpty else { return todayTrimp }
        let tauHours = RecoveryScoreConstants.Readiness.acuteFatigueTauHours
        return loads.reduce(0.0) { sum, load in
            sum + load.trimp * exp(-load.hoursAgo / tauHours)
        }
    }

    /// The points training since the morning reading takes off the morning
    /// score: the capacity map's distance below 100 for that acute load
    /// alone. Zero with no training since the reading.
    static func trainingPenalty(ctl: Double, acuteFatigue: Double) -> Double {
        RecoveryScoreConstants.Readiness.readinessAtZero
            - computeBaseReadiness(ctl: ctl, atl: 0, acuteFatigue: acuteFatigue)
    }

    /// The capacity map read at the ratio (ATL + acute fatigue) / CTL, with
    /// CTL floored at `capacityRatioCTLFloor`: below that base the ratio is
    /// taken against the floor, so the result is one continuous,
    /// non-decreasing function of CTL for a given load, with no switch
    /// between models at a threshold. `trainingPenalty` reads it with ATL 0.
    static func computeBaseReadiness(ctl: Double, atl: Double, acuteFatigue: Double) -> Double {
        let base = max(ctl, RecoveryScoreConstants.Readiness.capacityRatioCTLFloor)
        let capacityRatio = (atl + acuteFatigue) / base
        // A NaN ratio (NaN load) stays NaN, so `calculateReadiness`'s finite
        // guard degrades it to the midpoint; the map would read it as 100.
        return capacityRatio.isNaN ? capacityRatio : mapCapacityRatioToReadiness(capacityRatio)
    }

    /// Piecewise linear mapping: capacity ratio -> readiness (0-100).
    private static func mapCapacityRatioToReadiness(_ capacityRatio: Double) -> Double {
        let r = RecoveryScoreConstants.Readiness.self
        let breakpoints: [(ratio: Double, readiness: Double)] = [
            (0.0, r.readinessAtZero),
            (r.capacityRatioBreak1, r.readinessAtBreak1),
            (r.capacityRatioBreak2, r.readinessAtBreak2),
            (r.capacityRatioBreak3, r.readinessAtBreak3),
            (r.capacityRatioBreak4, r.readinessAtBreak4),
            (r.capacityRatioBreak5, r.readinessAtBreak5)
        ]
        guard capacityRatio > 0 else { return r.readinessAtZero }

        // empty-range-ok: `breakpoints` is a literal table declared just above
        // with a fixed set of entries; it cannot be empty.
        for i in 1 ..< breakpoints.count where capacityRatio <= breakpoints[i].ratio {
            let prev = breakpoints[i - 1]
            let curr = breakpoints[i]
            let t = (capacityRatio - prev.ratio) / (curr.ratio - prev.ratio)
            return prev.readiness - t * (prev.readiness - curr.readiness)
        }
        return r.readinessAtBreak5
    }

    /// The readiness band as a stable English identifier ("Ready",
    /// "Moderate", "Fatigued", "Rest") that code switches on
    /// (`PostExerciseCopy`). Screens show `displayReadinessLabel(for:recoveryScore:load:)`.
    ///
    /// Expects 0-10 scale input, but "expects" is not enough of a contract:
    /// `calculateReadiness` returns 0-100, so a caller that forgets
    /// `toTenScale` would get "Ready" for every value at or above 7 out of
    /// 100. Every call site converts first, so this is a latent trap rather
    /// than a live defect — but the signature invites it.
    ///
    /// The input is clamped to its documented domain, so an un-converted
    /// 0-100 value cannot masquerade as a maximal 0-10 one, and the
    /// thresholds are pinned by `ReadinessCalculationTests`.
    static func readinessLabel(for score: Double) -> String {
        let s = tenScaleClamped(score)
        if s >= RecoveryScoreConstants.ReadinessLabels.readyThreshold { return Band.ready }
        if s >= RecoveryScoreConstants.ReadinessLabels.moderateThreshold { return Band.moderate }
        if s >= RecoveryScoreConstants.ReadinessLabels.fatiguedThreshold { return Band.fatigued }
        return Band.rest
    }

    /// The band identifiers `readinessLabel(for:)` returns and every reader
    /// matches on, in one spelling.
    enum Band {
        static let ready = "Ready"
        static let moderate = "Moderate"
        static let fatigued = "Fatigued"
        static let rest = "Rest"
    }

    /// The band, held to "Moderate" unless the training advice gate allows
    /// a hard day (`TrainingAdviceGate.allowsPush`: a well-recovered
    /// morning score, 0-100 `recoveryScore`, and a clear load), so the label
    /// never reads "Ready" beside advice that holds the push. The number and
    /// the zone bar are the score's; only the word follows the advice.
    static func readinessLabel(for score: Double, recoveryScore: Double, load: TrainingAdviceGate.Load?) -> String {
        let label = readinessLabel(for: score)
        guard label == Band.ready, !TrainingAdviceGate.allowsPush(recoveryScore: recoveryScore, load: load) else { return label }
        return Band.moderate
    }

    /// `readinessLabel(for:recoveryScore:load:)` in `NarrativeLanguage`.
    static func displayReadinessLabel(for score: Double, recoveryScore: Double, load: TrainingAdviceGate.Load?) -> String {
        displayLabel(readinessLabel(for: score, recoveryScore: recoveryScore, load: load))
    }

    static func displayLabel(_ label: String) -> String {
        switch label {
        case Band.ready: String(localized: "Ready", bundle: NarrativeLanguage.bundle)
        case Band.moderate: String(localized: "Moderate", bundle: NarrativeLanguage.bundle)
        case Band.fatigued: String(localized: "Fatigued", bundle: NarrativeLanguage.bundle)
        default: String(localized: "Rest", bundle: NarrativeLanguage.bundle)
        }
    }

    /// Clamp a value onto the 0...10 readiness display scale.
    /// Non-finite degrades to the midpoint rather than to "Ready".
    static func tenScaleClamped(_ score: Double) -> Double {
        guard score.isFinite else {
            debugLog("[ReadinessScoring] tenScaleClamped: non-finite score mapped to the midpoint", level: .error)
            return RecoveryScoreConstants.ReadinessLabels.tenScaleMax / 2
        }
        return min(RecoveryScoreConstants.ReadinessLabels.tenScaleMax, max(0, score))
    }

    /// Short coaching message based on readiness level (expects 0-10 scale
    /// input), in `NarrativeLanguage`, with the whole load the training
    /// advice gate reads: the ratio (trusted once the chronic load is
    /// established), the form and the monotony. A load reason always
    /// outranks the score's message. The two messages that invite a hard day
    /// are given only when the gate allows one
    /// (`TrainingAdviceGate.allowsPush`, from the 0-100 morning
    /// `recoveryScore`); otherwise a high readiness says the load leaves room
    /// but recovery holds the hard day back.
    ///
    /// Does not surface the literal ACWR number in the
    /// coaching copy. ACWR is a sports-science term, not user-friendly,
    /// and per Impellizzeri 2020/2021 the ratio's signal value is weaker
    /// than the original Gabbett framing claimed. The function still
    /// consults the ratio to decide messaging; the display string
    /// describes the state rather than exposing the raw number.
    static func readinessMessage(for rawReadiness: Double, recoveryScore: Double, load: TrainingAdviceGate.Load?) -> String {
        if let loadMessage = recentLoadMessage(TrainingAdviceGate.assess(load), acwr: load?.acwr) { return loadMessage }
        // Same 0-10 domain as `readinessLabel`, clamped for the same reason.
        let readiness = tenScaleClamped(rawReadiness)
        if readiness >= RecoveryScoreConstants.ReadinessLabels.goodCapacity,
           !TrainingAdviceGate.allowsPush(recoveryScore: recoveryScore, load: load) {
            return String(localized: "Training load leaves room, but your recovery score holds back a hard day — keep the effort moderate", bundle: NarrativeLanguage.bundle)
        }
        if readiness >= RecoveryScoreConstants.ReadinessLabels.highCapacity {
            return String(localized: "Well within your capacity — great day for intense training", bundle: NarrativeLanguage.bundle)
        }
        if readiness >= RecoveryScoreConstants.ReadinessLabels.goodCapacity {
            return String(localized: "Good capacity available — you can push today", bundle: NarrativeLanguage.bundle)
        }
        if readiness >= RecoveryScoreConstants.ReadinessLabels.moderateCapacity {
            return String(localized: "Moderate readiness — listen to your body", bundle: NarrativeLanguage.bundle)
        }
        if readiness >= RecoveryScoreConstants.ReadinessLabels.significantFatigue {
            return String(localized: "Carrying significant fatigue — consider a lighter session", bundle: NarrativeLanguage.bundle)
        }
        return String(localized: "Low readiness — prioritize recovery today", bundle: NarrativeLanguage.bundle)
    }

    /// When the gate finds a load reason, that is surfaced as observational
    /// context — without the raw ACWR number or risk-prediction language.
    /// A ratio past `acwrSevere` asks for recovery outright. Nil when the
    /// load is clear.
    private static func recentLoadMessage(_ assessment: TrainingAdviceGate.Assessment, acwr: Double?) -> String? {
        if assessment.reasons.contains(.sharpIncrease), let acr = acwr, acr > RecoveryScoreConstants.ReadinessLabels.acwrSevere {
            return String(localized: "Recent load is well above your usual range — prioritize recovery today.", bundle: NarrativeLanguage.bundle)
        }
        return assessment.reasonLine(bundle: NarrativeLanguage.bundle)
    }
}
