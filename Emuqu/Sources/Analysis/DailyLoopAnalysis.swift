import Foundation

// MARK: - Daily Loop Analysis
//
// The "today, in one glance" loop story drawn by the Holistic Daily Report
// PDF. All copy is localized here, because the PDF draws it as-is.
//
// Inputs are value-typed snapshots — no live HealthKit, no
// SettingsManager fetch — so an instance can be safely passed across
// actors and rendered on any thread.
//
// The "loop" framing comes from WHOOP's monthly performance assessment
// + Garmin Training Readiness: the integrative judgement is whether
// today's training stress and today's recovery state are moving
// together (adapting) or against each other (high strain). Five
// states cover the cross-product:
//
//                    │  Easy Load    Mid Load    Hard Load
//   ─────────────────┼──────────────────────────────────────
//   High recovery    │  underloading  absorbing   absorbing
//   Mid  recovery    │  sustainable   sustainable sustainable
//   Low  recovery    │  backedOff     highStrain  highStrain
//
// `undetermined` is the cold-start case: no workout, no overnight
// reading, or fewer than three earlier nights to compare it against.

struct DailyLoopAnalysis {
    // MARK: Inputs

    let workoutSession: HRVSession?
    let overnightSession: HRVSession?
    let recentOvernightSessions: [HRVSession]
    let userMaxHR: Int
    /// Decides which night each overnight belongs to, as it does for the
    /// recovery score's baseline (`SleepSchedule.nightKey`).
    let sleepSchedule: SleepSchedule
    /// The training load the shared advice gate (`TrainingAdviceGate`) reads
    /// before any line here invites a hard day. Nil reads as a clear load.
    var adviceLoad: TrainingAdviceGate.Load?
    /// The FTPs the workout's power TSS is read at when it was stored with
    /// normalized power but no TSS (`preferredTrainingLoad`).
    var loadFTP: TrainingLoadPrecedence.FTPAnchors = .none

    /// This analysis with the workout's load read at `ftp`.
    func readingLoad(at ftp: TrainingLoadPrecedence.FTPAnchors) -> DailyLoopAnalysis {
        var copy = self
        copy.loadFTP = ftp
        return copy
    }

    // MARK: Loop classification

    enum LoopState {
        /// High recovery, real load — body adapting to the training stimulus.
        case absorbing
        /// High recovery, easy session — capacity for more if planned.
        case underloading
        /// Mid recovery + mid load — balanced rhythm.
        case sustainable
        /// Low recovery, easy session — backed off appropriately.
        case backedOff
        /// Low recovery, hard session — pushing the edge.
        case highStrain
        /// No overnight, no baseline, or no workout — cold-start state.
        case undetermined
    }

    enum IntensityClass { case easy, moderate, hard }

    /// The integrative judgement. Three buckets per axis × cross-product.
    ///
    /// Load-aware guard. Looking only at this morning's HRV vs baseline and
    /// today's workout intensity is not enough: at TSB −10 ("Sharp jump") a
    /// +21 % HRV bounce would read as `.underloading` ("room to push") and
    /// contradict the Training Load card beside it. An HRV bounce is what a
    /// body given space to recover shows; treating it as "primed to push"
    /// stacks more load on a system that is still absorbing.
    ///
    /// So when TSB ≤ −5 OR ACWR ≥ 1.3 (i.e. the user is genuinely
    /// loaded by the cumulative model), refuse the `.underloading`
    /// verdict no matter how high HRV is today. The body's job today
    /// is absorption; fall back to `.absorbing` (positive, but
    /// reframed as "let the work land" rather than "go again").
    var loopState: LoopState {
        // No z-score means no HRV data to call recovery from; a workout with
        // no α1 and no heart rate has no intensity to call (its `.easy` is a
        // fallback, not a reading). Either way the loop cannot be called.
        guard workoutSession != nil, hasIntensitySignal, let band = recoveryBand else { return .undetermined }
        switch (band, workoutIntensity) {
        case (.above, .easy):
            // The one case the cumulative-load guard exists for. "Room to
            // push" also needs the morning's recovery score to allow a hard
            // day; HRV above its baseline alone does not.
            if isCumulativelyLoaded { return .absorbing }
            return recoveryAllowsHardDay ? .underloading : .sustainable
        case (.above, .moderate), (.above, .hard):
            return .absorbing
        case (.within, _):
            return .sustainable
        case (.below, .easy):
            return .backedOff
        case (.below, .moderate), (.below, .hard):
            return .highStrain
        }
    }

    /// Today's HRV against the baseline on the score's own bands
    /// (`RecoveryScoreCalculator.hrvBaselineBand`). Nil without a z-score: no
    /// reading, under three baseline nights, or a reading the score replaced
    /// with the baseline.
    private var recoveryBand: HRVBaselineBand? {
        hrvZScore.flatMap { RecoveryScoreCalculator.hrvBaselineBand(z: $0) }
    }

    /// Cumulative-load guard. Reading from the workout's training snapshot keeps
    /// this purely value-typed (no actor hop). TSB −5 is the cut the Tomorrow
    /// line's absorbing branch uses to prescribe easy/rest; ACWR 1.3 is the
    /// lower edge of `ACWRBand.aboveUsual`. The Tomorrow line's own ACWR
    /// override starts higher, at 1.5 (`sharpIncrease`); between 1.3 and 1.5
    /// the state is `.absorbing` and its easy-day line already says to hold
    /// off on a quality session, so the two still agree.
    private var isCumulativelyLoaded: Bool {
        let snap = workoutSession?.trainingSnapshot
        if let tsb = snap?.tsb, tsb <= -5 { return true }
        if let acwr = snap?.acuteChronicRatio, acwr >= 1.3 { return true }
        return false
    }

    /// One-word label + supporting blurb. Used for the hero badge.
    var verdict: (label: String, blurb: String) {
        switch loopState {
        case .absorbing:
            absorbingVerdict
        case .underloading:
            underloadingVerdict
        case .sustainable:
            (String(localized: "Sustainable rhythm", bundle: LanguageManager.appBundle),
             String(localized: "Recovery and load are in balance. Body's keeping up with the training stimulus — keep going.", bundle: LanguageManager.appBundle))
        case .backedOff:
            (String(localized: "Wisely backed off", bundle: LanguageManager.appBundle),
             String(localized: "Recovery was below baseline and you kept it light. That's the right call — let the autonomic system catch up before the next quality session.", bundle: LanguageManager.appBundle))
        case .highStrain:
            (String(localized: "Pushing the edge", bundle: LanguageManager.appBundle),
             String(localized: "Recovery came in low and you trained hard anyway. One day is fine; if this pattern repeats for 3+ days, you're stacking load on top of accumulated fatigue — listen to your body.", bundle: LanguageManager.appBundle))
        case .undetermined:
            (String(localized: "Not enough data yet", bundle: LanguageManager.appBundle),
             String(localized: "Calling the loop needs a workout today and a morning HRV reading with at least three earlier nights to compare it against.", bundle: LanguageManager.appBundle))
        }
    }

    /// Split the `.absorbing` copy by today's intensity. When today
    /// was actually hard, the "you put real work into the system" line
    /// lands. When cumulative load (TSB / ACWR) tipped the state out of
    /// `.underloading` despite an easy day, the body is absorbing PAST work,
    /// not today's, and an easy walk must not be called "real work".
    private var absorbingVerdict: (label: String, blurb: String) {
        let label = String(localized: "Absorbing the load", bundle: LanguageManager.appBundle)
        guard workoutIntensity == .easy else {
            return (label, String(localized: "Strong morning recovery and you put real work into the system. Body's adapting — this is what training looks like when it's working.", bundle: LanguageManager.appBundle))
        }
        return (label, String(localized: "HRV came in above baseline because the body needed it — your acute load is still elevated against your fitness. Today's easy session was the right call. Let the past work land before adding more.", bundle: LanguageManager.appBundle))
    }

    /// `.underloading` invites a quality session only when the advice gate
    /// is clear. When the gate holds the push, the hero says the load is
    /// still being absorbed and gives the gate's reason instead.
    private var underloadingVerdict: (label: String, blurb: String) {
        guard allowsHardDay else {
            let reason = TrainingAdviceGate.assess(adviceLoad).reasonLine(bundle: LanguageManager.appBundle)
            return (String(localized: "Absorbing the load", bundle: LanguageManager.appBundle),
                    reason ?? String(localized: "You had the budget for more. Not a problem — recovery is still recovery — but your recent training load says to keep the next session at normal effort rather than going hard.", bundle: LanguageManager.appBundle))
        }
        return (String(localized: "Underloading — room to push", bundle: LanguageManager.appBundle),
                String(localized: "HRV came in above baseline and today's session was easy. Body's primed for a quality session if your plan calls for one.", bundle: LanguageManager.appBundle))
    }

    /// Color-bucket for tinting the hero / badge / accents. Caller maps
    /// to the platform-specific color value (UIColor for PDF, Color for
    /// SwiftUI). Three buckets keep the visual vocabulary tight.
    enum VerdictTone { case positive, neutral, caution }
    var verdictTone: VerdictTone {
        switch loopState {
        case .absorbing, .underloading, .sustainable: return .positive
        case .backedOff: return .neutral
        case .highStrain: return .caution
        case .undetermined: return .neutral
        }
    }

    // MARK: Workout intensity

    /// α1 + peak HR fused classification, mirroring the verdict logic in
    /// WorkoutPDFReport. Without metadata, or without α1 and heart rate,
    /// this falls back to `.easy`; `hasIntensitySignal` says whether it was
    /// measured, and the loop and the paragraph only use it when it was.
    var workoutIntensity: IntensityClass {
        guard let meta = workoutSession?.workoutMetadata else { return .easy }
        let alphas = (meta.samples ?? []).compactMap(\.alpha1)
        let avgAlpha = alphas.isEmpty ? nil : alphas.reduce(0, +) / Double(alphas.count)
        let peakHR = meta.samples?.compactMap { $0.heartRate }.max()
        let pctMax = peakHR.map { Double($0) / Double(userMaxHR) } ?? 0
        if let a = avgAlpha, a >= 0.75, pctMax < 0.75 { return .easy }
        if let a = avgAlpha, a < 0.50 { return .hard }
        if pctMax >= 0.85 { return .hard }
        if pctMax >= 0.70 { return .moderate }
        return .easy
    }

    /// Whether the workout carries anything to classify intensity from: an
    /// α1 sample, or a heart-rate sample with a usable max HR.
    var hasIntensitySignal: Bool {
        guard let samples = workoutSession?.workoutMetadata?.samples else { return false }
        return samples.contains { $0.alpha1 != nil || ($0.heartRate != nil && userMaxHR > 0) }
    }

    // MARK: Recovery vs baseline

    // Uses the log / Smallest-Worthwhile-Change method
    // the recovery score itself uses (Plews et al. 2013; Buchheit 2014; the
    // same method as BaselineTracker + HRVDetailV2View). RMSSD is
    // log-normally distributed, so an ARITHMETIC mean of raw RMSSD
    // plus a fixed ±5% threshold is statistically wrong on two counts: the
    // arithmetic mean is biased upward, and a raw percentage ignores the
    // person's own day-to-day variability; the card could then announce
    // "85% above baseline" while the recovery score — which compares
    // ln(RMSSD) to the geometric baseline in units of SD and treats ±0.5 SD
    // as "no meaningful change" (the SWC deadband) — scores HRV as neutral.
    // Both use the same geometric baseline and the score's own band function
    // (`RecoveryScoreCalculator.hrvBaselineBand`), so the narrative and the
    // score can't contradict.

    /// ln(RMSSD) baseline (mean + sample SD) over the nights the recovery
    /// score's baseline holds for today's reading
    /// (`BaselineTracker.baselineRMSSDs(rebuiltFrom:beforeNightOf:sleepSchedule:)`):
    /// the same gates (finished, HRV-reliable, structurally sound
    /// overnights), one reading per night, only nights before today's, the
    /// 60 most recent. A reading is never compared to a baseline that
    /// contains it or any night after it. At least
    /// `RecoveryBaselineStats.minimumDays` readings required. The caller
    /// decides how far back `recentOvernightSessions` reaches.
    ///
    /// Its own filter (overnight, reliable, started before today) left in
    /// what the score's baseline leaves out: four-minute windows, both halves
    /// of a split night, and the earlier segment of today's own night.
    ///
    /// The SD floor AND the estimator must be `BaselineTracker`'s, not a
    /// local copy: a local floor drifts (10x too small is the observed size),
    /// and a plain sample SD ignores the sqrt(7/n) widening `BaselineTracker`
    /// applies below a seven-night window (see `widenedLnSD`). With three
    /// nights the z-scores differ by 1.53x, so this surface and the recovery
    /// score disagree about whether the morning was below baseline — while
    /// the doc comment on `hrvZScore` says they cannot. Both call the same
    /// function, which is the only way this stays true.
    private var lnRmssdBaseline: (mean: Double, sd: Double)? {
        guard let today = overnightSession else { return nil }
        let nights = BaselineTracker.baselineRMSSDs(
            rebuiltFrom: recentOvernightSessions, beforeNightOf: today, sleepSchedule: sleepSchedule
        )
        let minimumNights = BaselineTracker.RecoveryBaselineStats.minimumDays
        let lnValues = nights.filter { $0 > 0 }.map { log($0) }
        guard nights.count >= minimumNights, lnValues.count >= minimumNights else { return nil }
        let mean = lnValues.reduce(0, +) / Double(lnValues.count)
        let sd = max(BaselineTracker.widenedLnSD(lnValues), BaselineConstants.lnRmssdSDFloor)
        return (mean, sd)
    }

    /// Geometric baseline RMSSD = exp(mean of ln(RMSSD)) — the correct central
    /// tendency for log-normal RMSSD, and the same value the recovery score and
    /// HRV detail view compare against.
    var recoveryBaselineRMSSD: Double? {
        lnRmssdBaseline.map { exp($0.mean) }
    }

    /// z-score of today's ln(RMSSD) against the log baseline — the exact
    /// quantity the recovery score's HRV factor is built from. Nil for a
    /// reading the score replaced with the baseline.
    var hrvZScore: Double? {
        guard overnightReplacedByBaseline == nil, let today = overnightSession?.rmssd, today > 0,
              let b = lnRmssdBaseline
        else { return nil }
        return (log(today) - b.mean) / b.sd
    }

    /// Why the score replaced the morning's HRV reading with the baseline;
    /// nil when it scored the reading (`HRVReadingSetAside.replacedByBaseline`).
    /// The loop then neither grades nor quotes it.
    var overnightReplacedByBaseline: HRVReadingSetAside? {
        HRVReadingSetAside.replacedByBaseline(overnightSession?.hrvDataQuality, baselineKnown: lnRmssdBaseline != nil)
    }

    var isRecoveryAboveBaseline: Bool {
        recoveryBand == .above
    }

    var isRecoveryBelowBaseline: Bool {
        recoveryBand == .below
    }

    /// HRV delta as a percentage versus the geometric baseline — positive =
    /// above, negative = below. Nil when no baseline exists. Used only for the
    /// narrative readout; the above/below CLASSIFICATION uses the SWC z-band so
    /// it can't disagree with the score.
    var hrvPercentVsBaseline: Double? {
        guard overnightReplacedByBaseline == nil, let today = overnightSession?.rmssd, today > 0,
              let baseline = recoveryBaselineRMSSD, baseline > 0
        else { return nil }
        return (today / baseline - 1) * 100
    }

    // MARK: The Loop paragraph + Tomorrow line

    /// Cause-and-effect prose: connects this morning's recovery to
    /// today's training output and explains why the combination
    /// matters. Drawn in the PDF's "THE LOOP" section.
    var loopParagraph: String {
        [hrvOpening, workoutLine, loopExplanation].compactMap { $0 }.joined(separator: " ")
    }

    /// What the day's session was, as a whole sentence so it translates. The
    /// load figure is left out when the workout recorded none, rather than
    /// claiming a load of 0. Nil when the intensity was not measured, rather
    /// than calling an unclassified session easy.
    private var workoutLine: String? {
        guard hasIntensitySignal else { return nil }
        guard let load = workoutLoad else {
            switch workoutIntensity {
            case .easy: return String(localized: "Today's session was easy and aerobic.", bundle: LanguageManager.appBundle)
            case .moderate: return String(localized: "Today's session was of moderate intensity.", bundle: LanguageManager.appBundle)
            case .hard: return String(localized: "Today's session was hard.", bundle: LanguageManager.appBundle)
            }
        }
        switch workoutIntensity {
        case .easy: return String(localized: "Today's easy aerobic session added a training load of \(load).", bundle: LanguageManager.appBundle)
        case .moderate: return String(localized: "Today's moderate-intensity session added a training load of \(load).", bundle: LanguageManager.appBundle)
        case .hard: return String(localized: "Today's hard session added a training load of \(load).", bundle: LanguageManager.appBundle)
        }
    }

    /// The workout's training load as every other surface shows it
    /// (`WorkoutMetadata.preferredTrainingLoad`): power TSS first, then the
    /// route estimate when it replaces a strap dropout, hrTSS, METs and the
    /// TRIMP tiers, all on the TSS scale ATL and CTL count. Nil when the
    /// workout carries no load at all.
    private var workoutLoad: Int? {
        guard let meta = workoutSession?.workoutMetadata else { return nil }
        let load = meta.preferredTrainingLoad(ftp: loadFTP, heartRate: WorkoutLoadRestingHR.anchors)
        guard let value = load?.value, value > 0 else { return nil }
        return Int(value.rounded())
    }

    /// A move inside the score's band isn't meaningful — it's the band the
    /// recovery score treats as neutral — so say that instead of quoting a
    /// percentage the score won't act on. A reading the score replaced with
    /// the baseline is not quoted: the opening says what happened to it.
    private var hrvOpening: String {
        if let reason = overnightReplacedByBaseline { return ScoreBreakdownCopy.setAsideSentence(reason, baselineKnown: true) }
        if let band = recoveryBand, let pct = hrvPercentVsBaseline {
            guard band != .within else {
                return String(localized: "Your HRV was in line with your baseline this morning.", bundle: LanguageManager.appBundle)
            }
            let magnitude = abs(Int(pct.rounded()))
            return pct >= 0
                ? String(localized: "Your HRV came in \(magnitude)% above baseline this morning.", bundle: LanguageManager.appBundle)
                : String(localized: "Your HRV came in \(magnitude)% below baseline this morning.", bundle: LanguageManager.appBundle)
        }
        if let rmssd = overnightSession?.rmssd {
            return String(localized: "Your HRV came in at \(Int(rmssd.rounded())) ms this morning.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "There was no morning HRV reading.", bundle: LanguageManager.appBundle)
    }

    /// What that combination means, per loop state.
    private var loopExplanation: String {
        switch loopState {
        case .absorbing:
            absorbingExplanation
        case .underloading:
            underloadingExplanation
        case .sustainable:
            String(localized: "Recovery and load are tracking together — neither outpacing the other. This is the steady-state rhythm that produces fitness over months without breakdown.", bundle: LanguageManager.appBundle)
        case .backedOff:
            String(localized: "You read the signal correctly. When morning HRV is below baseline, an easy day buys back the autonomic capacity needed for the next quality session.", bundle: LanguageManager.appBundle)
        case .highStrain:
            String(localized: "One day with this combination is fine — fitness sometimes wins on willpower. Repeated, it stops being adaptation and starts being damage. Watch your training-load chart and HRV trend over the next 2-3 days.", bundle: LanguageManager.appBundle)
        case .undetermined:
            String(localized: "Train today as planned. The loop story sharpens once a baseline of overnight readings is in place.", bundle: LanguageManager.appBundle)
        }
    }

    /// Room for more today, but a hard day is offered only when the advice
    /// gate finds nothing in the load against it.
    private var underloadingExplanation: String {
        guard allowsHardDay else {
            return String(localized: "You had the budget for more. Not a problem — recovery is still recovery — but your recent training load says to keep the next session at normal effort rather than going hard.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "You had the budget for more. Not a problem — recovery is still recovery — but if your plan calls for a hard day soon, today is a green light.", bundle: LanguageManager.appBundle)
    }

    /// Whether the shared advice gate allows a hard day: the morning's
    /// recovery score well recovered and a clear load
    /// (`TrainingAdviceGate.allowsPush`). A morning with no score allows none.
    private var allowsHardDay: Bool {
        guard let score = overnightSession?.recoveryScore else { return false }
        return TrainingAdviceGate.allowsPush(recoveryScore: score * 10, load: adviceLoad)
    }

    /// The recovery half of `TrainingAdviceGate.allowsPush`, which the loop
    /// state reads before the load is weighed.
    private var recoveryAllowsHardDay: Bool {
        guard let score = overnightSession?.recoveryScore else { return false }
        return TrainingAdviceGate.allowsPush(recoveryScore: score * 10, load: nil)
    }

    /// An easy day while absorbing is the past load landing; a harder one is
    /// today's stimulus being absorbed.
    private var absorbingExplanation: String {
        guard workoutIntensity == .easy else {
            return String(localized: "That combination — high recovery + real training stress — is what adaptation looks like. The autonomic system was ready, the body absorbed the load, and you'll come out the other side fitter.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "That HRV bounce is the body finally getting room — your acute load is still riding above fitness. Today's easy day was right; absorption matters more than another stimulus when you're in this zone.", bundle: LanguageManager.appBundle)
    }

    /// Tomorrow's prescription. Specific actions only — no generic
    /// "rest" or "listen to your body" lines.
    var tomorrowAction: String {
        let snap = workoutSession?.trainingSnapshot
        let tsb = snap?.tsb
        if let acwr = snap?.acuteChronicRatio, acwr >= 1.5 {
            return String(localized: "Recent training is well above your usual range. Easy day or full rest tomorrow regardless of how recovery looks — the heavier-than-usual load needs absorption time.", bundle: LanguageManager.appBundle)
        }
        switch loopState {
        case .absorbing:
            return absorbingAction(tsb: tsb)
        case .underloading:
            return underloadingAction(tsb: tsb)
        case .sustainable:
            return String(localized: "Train as planned. Steady rhythm is producing fitness — don't disrupt it for novelty.", bundle: LanguageManager.appBundle)
        case .backedOff:
            return String(localized: "Another easy day or active recovery — let HRV climb back to baseline before the next quality session.", bundle: LanguageManager.appBundle)
        case .highStrain:
            return String(localized: "Easy 30-45 min Z2 or full rest. Skip the next interval session until HRV recovers — pattern protection matters more than today's planned session.", bundle: LanguageManager.appBundle)
        case .undetermined:
            return String(localized: "Train as planned. Once a few overnight readings build up, this section will get more specific.", bundle: LanguageManager.appBundle)
        }
    }

    private func underloadingAction(tsb: Double?) -> String {
        guard allowsHardDay else { return heldLoadAction }
        if let tsb, tsb > 5 {
            let tsbText = Self.signed(tsb)
            return String(localized: "TSB is \(tsbText) and recovery is strong — open window for intervals or a long aerobic session.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Window for a quality session if your plan calls for one. Otherwise easy aerobic to bank volume.", bundle: LanguageManager.appBundle)
    }

    private func absorbingAction(tsb: Double?) -> String {
        guard workoutIntensity == .easy else {
            guard allowsHardDay else { return heldLoadAction }
            return String(localized: "Quality session tomorrow if planned, or easy 30-45 min Z2 — both are sustainable from here.", bundle: LanguageManager.appBundle)
        }
        if let tsb, tsb <= -5 {
            let tsbText = Self.signed(tsb)
            return String(localized: "TSB is \(tsbText) — body's still digesting recent load. Easy 30-45 min Z2 or rest tomorrow; save the next quality session for when TSB climbs back toward zero.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Easy aerobic or rest tomorrow — the recent load is still being absorbed. Hold off on a quality session until acute load eases.", bundle: LanguageManager.appBundle)
    }

    /// Tomorrow's line when the advice gate holds the push: an easy day when
    /// it asks for an easier session (`.easier`), normal training without a
    /// hard day when it only holds the push (`.holdPush`).
    private var heldLoadAction: String {
        guard TrainingAdviceGate.level(adviceLoad) == .easier else {
            return String(localized: "Normal training is on the table — listen to how the warm-up feels.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Easy aerobic or rest tomorrow — the recent load is still being absorbed. Hold off on a quality session until acute load eases.", bundle: LanguageManager.appBundle)
    }

    /// A whole number with an explicit sign ("+7", "-12"), in the app locale.
    private static func signed(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)).sign(strategy: .always()).locale(LanguageManager.appLocale))
    }
}
