import Foundation

/// Live readiness — the dashboard hero's "where am I right now" number.
///
/// The morning Recovery Score is frozen at acceptance: it's what the night
/// gave you. Readiness is *that* score, plus everything that has happened
/// since — today's workout, ATL still dissipating, hours spent recovering.
/// A 93 "Excellent" morning still gets pulled down by a hard afternoon run,
/// and a 60 "Fair" morning recovers as a rest day passes.
///
/// A pure helper so the Dashboard v2 hero and the
/// "why readiness is here" detail panel can both call it without re-deriving
/// half-a-dozen interpolations from `@ObservedObject` state.
struct LiveReadiness {
    /// 0-100 — what we render in the hero ring.
    let score: Double
    /// 0-100 — the frozen morning recovery score that fed readiness.
    let morningRecovery: Double
    /// 0-100 — readiness as the model read it at the morning anchor: the
    /// frozen ATL/CTL snapshot with no acute fatigue and no dissipation yet,
    /// the inputs acceptance freezes. The drift flags and the headline's
    /// "from this morning" numbers measure from here, so a model/recovery
    /// gap that already existed at the reading is not told as a change.
    let morningReadiness: Double
    /// Hours elapsed since the morning session ended. Drives intra-day
    /// fatigue dissipation.
    let hoursSinceMorning: Double
    /// Sum of TRIMP from workouts in the last 72h (after exponential decay
    /// is applied — i.e. what the readiness math actually consumed).
    let acuteFatigueLoad: Double
    /// Today's accumulated TRIMP (raw, undecayed). What the user did today.
    let todayTrimp: Double
    /// ATL/CTL ratio at the moment of compute. Surfaced to the panel as
    /// "load relative to fitness."
    let acuteChronicRatio: Double?
    /// The load the shared training advice gate reads for the headline:
    /// the interpolated ratio and form, and the week's Foster monotony.
    /// Nil without live training metrics.
    private(set) var adviceLoad: TrainingAdviceGate.Load?
    /// True when `score` is at least 3 points below `morningReadiness`:
    /// training since the morning anchor has pulled it down. Lets the
    /// headline say "your afternoon run pulled this down" instead of
    /// repeating the morning copy.
    let pulledDownByTodaysTraining: Bool
    /// True when `score` is at least 3 points above `morningReadiness`:
    /// fatigue dissipation since morning has lifted readiness above where
    /// it started (rest day, ATL bleeding off).
    let liftedByRecovery: Bool
    /// The day's marquee workout — the one worth naming in narrative copy.
    /// Picked as the highest-TRIMP today; nil on rest days. Lets the panel
    /// say "45-min run (heavy load) pulled this down" instead of leaning on raw
    /// TRIMP numbers per the Joystick playbook's "hide millisecond, show
    /// verdict" rule.
    let todayPrimaryWorkout: WorkoutDescriptor?

    /// Compute live readiness from a morning recovery score and current
    /// training metrics. The recovery score is taken as a primary input
    /// rather than read off the session so callers can pass a pre-acceptance
    /// live calculation (for sessions that haven't frozen their score yet).
    ///
    /// - Parameters:
    ///   - recoveryScore: Morning recovery score on the 0–100 scale.
    ///   - morningSession: Today's overnight session — used for the frozen
    ///     ATL/CTL snapshot and the session end time that anchors
    ///     `hoursSinceMorning`. Nil-tolerant for callers that don't have a
    ///     session at all (degrades to a no-context, anchor-now readout).
    ///   - liveMetrics: Current `TrainingMetricsCache` snapshot. Nil-tolerant
    ///     too — we degrade to "readiness == recoveryScore" when training
    ///     data hasn't synced, so the hero still renders an honest number.
    ///   - now: Injectable clock for deterministic tests.
    static func compute(
        recoveryScore: Double,
        morningSession: HRVSession?,
        liveMetrics: TrainingMetrics?,
        now: Date = Date()
    ) -> LiveReadiness {
        let sessionEnd = morningSession?.endDate ?? morningSession?.startDate ?? now
        let hoursSinceMorning = max(0, now.timeIntervalSince(sessionEnd) / 3_600.0)
        guard let live = liveMetrics else {
            return morningOnly(recoveryScore: recoveryScore, hoursSinceMorning: hoursSinceMorning)
        }
        let interpolated = interpolatedLoad(
            morningSession: morningSession, live: live, hoursSinceMorning: hoursSinceMorning
        )
        // Acute fatigue counts only workouts the frozen morning ATL does not
        // carry: those since the start of the morning reading's day (the
        // snapshot is ATL through the day before). Earlier workouts are in
        // that ATL already, so their 24h-decayed term would double-count them,
        // on rest days and training days alike. Later ones keep decaying
        // across midnight until the next morning reading re-anchors.
        let anchor = Calendar.current.startOfDay(for: sessionEnd)
        let recentLoads = workoutLoads(from: live, since: anchor, now: now)
        return readiness(
            recoveryScore: recoveryScore, hoursSinceMorning: hoursSinceMorning,
            live: live, interpolated: interpolated, recentLoads: recentLoads, now: now
        ).holdingPush(for: morningSession)
    }

    /// Gives the advice load what this readiness and the morning's score say
    /// about a hard day, so the readiness word is held as the other screens'.
    private func holdingPush(for session: HRVSession?) -> LiveReadiness {
        var held = self
        held.adviceLoad?.trainedSinceReading = pulledDownByTodaysTraining
        held.adviceLoad = held.adviceLoad.holding(for: session?.scoreBreakdown)
        return held
    }

    private static func readiness(
        recoveryScore: Double,
        hoursSinceMorning: Double,
        live: TrainingMetrics,
        interpolated: InterpolatedLoad,
        recentLoads: [RecoveryScoreCalculator.WorkoutLoad]?,
        now: Date
    ) -> LiveReadiness {
        let score = ReadinessScoring.calculateReadiness(
            recoveryScore: recoveryScore, todayTrimp: live.todayTrimp,
            ctl: interpolated.ctl, atl: interpolated.atl,
            morningATL: interpolated.morningATLForReadiness,
            acuteChronicRatio: interpolated.acr, recentWorkoutLoads: recentLoads
        )
        let anchorScore = morningReadiness(recoveryScore: recoveryScore, interpolated: interpolated)
        return LiveReadiness(
            score: score, morningRecovery: recoveryScore, morningReadiness: anchorScore,
            hoursSinceMorning: hoursSinceMorning,
            acuteFatigueLoad: ReadinessScoring.rawAcuteFatigue(todayTrimp: live.todayTrimp, recentWorkoutLoads: recentLoads),
            todayTrimp: live.todayTrimp, acuteChronicRatio: interpolated.acr,
            adviceLoad: gateLoad(interpolated: interpolated, live: live, now: now),
            pulledDownByTodaysTraining: anchorScore - score >= 3, liftedByRecovery: score - anchorScore >= 3,
            todayPrimaryWorkout: WorkoutDescriptor.todayPrimary(
                from: live.todayWorkouts.isEmpty ? live.recentWorkouts : live.todayWorkouts,
                now: now
            )
        )
    }

    /// Live readiness for `reading`, from its stored score, else its ANS
    /// readiness, as the Dashboard's ring shows it. Nil when it has neither.
    /// The Dashboard's "let it absorb" and the advice surfaces' hold
    /// (`TrainingLoad.trainedSinceReading`) are both this value's
    /// `pulledDownByTodaysTraining`.
    static func forReading(_ reading: HRVSession, metrics: TrainingMetrics?, now: Date = Date()) -> LiveReadiness? {
        guard let score01 = reading.recoveryScore ?? reading.readinessScore else { return nil }
        return compute(recoveryScore: score01 * 10, morningSession: reading, liveMetrics: metrics, now: now)
    }

    /// Without live training metrics we can't compute drift. The morning score
    /// is returned as readiness so the hero still renders something honest — it
    /// just won't move during the day.
    private static func morningOnly(recoveryScore: Double, hoursSinceMorning: Double) -> LiveReadiness {
        LiveReadiness(
            score: recoveryScore,
            morningRecovery: recoveryScore,
            morningReadiness: recoveryScore,
            hoursSinceMorning: hoursSinceMorning,
            acuteFatigueLoad: 0,
            todayTrimp: 0,
            acuteChronicRatio: nil,
            adviceLoad: nil,
            pulledDownByTodaysTraining: false,
            liftedByRecovery: false,
            todayPrimaryWorkout: nil
        )
    }

    /// The gate's view of the same interpolated load the score used, with the
    /// monotony of the last seven days of live TRIMP.
    private static func gateLoad(interpolated: InterpolatedLoad, live: TrainingMetrics, now: Date) -> TrainingAdviceGate.Load {
        var load = TrainingAdviceGate.Load(metrics: live, referenceDate: now)
        load.acwr = interpolated.acr
        load.ctl = interpolated.ctl
        load.tsb = interpolated.ctl - interpolated.atl
        return load
    }

    /// Readiness at the morning anchor: the frozen ATL/CTL snapshot with no
    /// acute fatigue and no dissipation, the same inputs acceptance freezes
    /// (`ReanalysisService.computeFrozenReadiness`). Equals the live score at
    /// hour 0 when nothing has been trained since the anchor.
    private static func morningReadiness(recoveryScore: Double, interpolated: InterpolatedLoad) -> Double {
        let atl = interpolated.morningATL
        let ctl = interpolated.morningCTL
        return ReadinessScoring.calculateReadiness(
            recoveryScore: recoveryScore, todayTrimp: 0, ctl: ctl, atl: atl,
            morningATL: atl, acuteChronicRatio: ctl > 0 ? atl / ctl : nil
        )
    }

    /// ATL/CTL blended between this morning's frozen snapshot and today's live
    /// values, plus the anchor the freshness bonus is measured from and the
    /// frozen snapshot itself.
    struct InterpolatedLoad {
        let atl: Double
        let ctl: Double
        let acr: Double?
        let morningATLForReadiness: Double
        let morningATL: Double
        let morningCTL: Double
    }

    /// ATL/CTL are interpolated between the frozen morning values and the
    /// stepped EWMA values via dayFraction, so readiness matches the accepted
    /// score at acceptance time and gradually relaxes as real hours pass.
    ///
    /// When the morning context is missing (no session, or a session whose
    /// training snapshot did not persist), the live values are the anchor:
    /// there is no frozen morning load to blend from. A zero anchor instead
    /// read a trained athlete as carrying no load at all, so the morning
    /// readiness, the freshness bonus and the blended ATL/CTL all started
    /// from an untrained athlete and ramped toward the real load across the
    /// day.
    private static func interpolatedLoad(
        morningSession: HRVSession?,
        live: TrainingMetrics,
        hoursSinceMorning: Double
    ) -> InterpolatedLoad {
        let morningContext = morningSession?.trainingSnapshot
            ?? morningSession?.analysisResult?.trainingContext
        let morningATL = morningContext?.atl ?? live.atl
        let morningCTL = morningContext?.ctl ?? live.ctl
        let dayFraction = min(max(hoursSinceMorning / 24.0, 0), 1.0)
        let effectiveATL = morningATL + (live.atl - morningATL) * dayFraction
        let effectiveCTL = morningCTL + (live.ctl - morningCTL) * dayFraction
        // For stale sessions (>24h since acceptance) the frozen morning ATL is
        // yesterday's snapshot — no longer a meaningful "this morning" anchor
        // for the freshness bonus. Using the interpolated value collapses the
        // bonus to zero rather than rewarding multi-day decay.
        return InterpolatedLoad(
            atl: effectiveATL, ctl: effectiveCTL,
            acr: effectiveCTL > 0 ? effectiveATL / effectiveCTL : nil,
            morningATLForReadiness: dayFraction >= 1.0 ? effectiveATL : morningATL,
            morningATL: morningATL, morningCTL: morningCTL
        )
    }

    /// Headline copy for the explain panel, in `NarrativeLanguage`. Names the
    /// day's main event when there is one — the workout that pulled readiness
    /// down, or the rest that lifted it. Falls back to the calculator's stock
    /// readiness message when neither story applies.
    var headline: String {
        let drop = Int((morningReadiness - score).rounded())
        let lift = Int((score - morningReadiness).rounded())
        if pulledDownByTodaysTraining {
            if let w = todayPrimaryWorkout {
                let phrase = w.phrase
                return String(localized: "Your \(phrase) pulled readiness down about \(drop) from this morning.", bundle: NarrativeLanguage.bundle)
            }
            // No workout today but readiness still dragged: a workout since
            // the morning reading's day began (last evening, before the
            // next reading) decaying via the 24h acute-fatigue term, or the
            // ATL/CTL interpolation and ACWR penalty moving the model.
            return String(localized: "Recent training is pulling readiness about \(drop) below this morning.", bundle: NarrativeLanguage.bundle)
        }
        if liftedByRecovery {
            return String(localized: "Fatigue is dissipating through the day — readiness is up about \(lift) from this morning.", bundle: NarrativeLanguage.bundle)
        }
        return ReadinessScoring.readinessMessage(for: score / 10, recoveryScore: morningRecovery, load: adviceLoad)
    }

    /// Optional one-liner for the Today's Loop card under the medallion, in
    /// `NarrativeLanguage`. Only returns when there's a story the morning
    /// verdict's stock copy won't tell — so the dashboard can fall back to
    /// the canonical verdict ladder for ordinary days.
    var loopCardText: String? {
        // Name today's marquee workout when one exists; otherwise speak of
        // "recent training" so a yesterday-evening run pulling on this
        // morning's readiness doesn't get mislabeled as "today's main event."
        if pulledDownByTodaysTraining, let w = todayPrimaryWorkout {
            let phrase = w.phrase
            return String(localized: "Your \(phrase) is the day's main event — let it absorb.", bundle: NarrativeLanguage.bundle)
        }
        if pulledDownByTodaysTraining {
            return String(localized: "Recent training is still in your legs — let it absorb.", bundle: NarrativeLanguage.bundle)
        }
        if liftedByRecovery {
            return String(localized: "Body is using the day to recover — readiness is climbing.", bundle: NarrativeLanguage.bundle)
        }
        return nil
    }

    // MARK: - Helpers

    /// Build the WorkoutLoad array `RecoveryScoreCalculator.calculateReadiness`
    /// expects: every workout of the last 72h with a positive load, hours-ago
    /// measured from `now`. Nil when there is none. `compute` narrows it to
    /// the workouts since the morning anchor (`workoutLoads(from:since:now:)`).
    static func recentWorkoutLoads(
        from metrics: TrainingMetrics,
        now: Date = Date()
    ) -> [RecoveryScoreCalculator.WorkoutLoad]? {
        let cutoff: TimeInterval = 72 * 3600
        let loads = metrics.recentWorkouts.compactMap { workout -> RecoveryScoreCalculator.WorkoutLoad? in
            let elapsed = now.timeIntervalSince(workout.date)
            guard elapsed >= 0, elapsed <= cutoff else { return nil }
            let trimp = workout.userScaledLoad
            guard trimp > 0 else { return nil }
            return RecoveryScoreCalculator.WorkoutLoad(
                hoursAgo: elapsed / 3600.0,
                trimp: trimp
            )
        }
        return loads.isEmpty ? nil : loads
    }

    /// `recentWorkoutLoads(from:now:)` limited to workouts on or after
    /// `anchor`, the start of the morning reading's day. Nil when none is.
    private static func workoutLoads(
        from metrics: TrainingMetrics,
        since anchor: Date,
        now: Date
    ) -> [RecoveryScoreCalculator.WorkoutLoad]? {
        let hoursSinceAnchor = now.timeIntervalSince(anchor) / 3_600.0
        let loads = recentWorkoutLoads(from: metrics, now: now)?.filter { $0.hoursAgo <= hoursSinceAnchor } ?? []
        return loads.isEmpty ? nil : loads
    }
}

/// Plain-language summary of a single workout — enough for narrative copy
/// without surfacing TRIMP or HR averages directly. The Joystick playbook
/// is consistent: "show the verdict, hide the millisecond." Same rule
/// applies here — name the workout the way a coach would.
struct WorkoutDescriptor: Equatable {
    /// Lowercased everyday English word for the activity ("run", "ride",
    /// "walk", "swim", "strength session", "workout"): a stable identifier.
    /// `phrase` shows it in `NarrativeLanguage`.
    let typeLabel: String
    /// Rounded duration in whole minutes. Workouts under a minute get
    /// floored to 1 — saying "0-min run" reads worse than the rounding lie.
    let durationMinutes: Int
    /// The workout's load band. The summary's chip names its intensity.
    let loadLevel: TrainingLoadBands.Level
    /// Underlying TRIMP, kept for any caller that wants to show the raw
    /// number. Panel copy avoids it; the chart story lives elsewhere.
    let trimp: Double

    /// One short phrase ready to drop into a sentence, in
    /// `NarrativeLanguage`: "45-min run (heavy load)", "22-min walk (light
    /// load)".
    var phrase: String {
        let minutes = durationMinutes
        let activity = WorkoutDescriptorCopy.activity(typeLabel)
        let load = WorkoutDescriptorCopy.load(loadLevel)
        return String(localized: "\(minutes)-min \(activity) (\(load))", bundle: NarrativeLanguage.bundle)
    }

    /// Maximum plausible duration for a single workout we'd feature in the
    /// daily narrative. HealthKit occasionally surfaces "workouts" of 12+
    /// hours — sleep tracking imported as a workout, an Apple Watch session
    /// that never auto-stopped, an old ride sensor that dumped a stale
    /// session. Saying "your 827-min run (heavy load) is the day's main event"
    /// reads as a bug to anyone who sees it. Cap at 6 hours; longer entries
    /// get filtered out of the marquee pool. (They still count toward
    /// TRIMP and ATL — only the narrative slot rejects them.)
    private static let maxNarrativeDurationMinutes: Double = 360

    /// Pick the day's marquee workout to feature in narrative copy. TODAY
    /// only — a yesterday-evening run is still pulling on readiness via the
    /// 24h acute-fatigue decay, but it's not "the day's main event" of
    /// today's day, and naming it as such reads as a bug at 3 AM when the
    /// user knows they haven't done anything yet. The residual-fatigue
    /// signal is conveyed by `loopCardText`'s generic copy instead.
    static func todayPrimary(
        from workouts: [HealthKitManager.WorkoutSummary],
        now: Date = Date()
    ) -> WorkoutDescriptor? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let candidates = workouts.filter {
            $0.durationMinutes > 0
                && $0.durationMinutes <= maxNarrativeDurationMinutes
                && cal.isDate($0.date, inSameDayAs: today)
        }
        guard let pick = candidates.max(by: { $0.userScaledLoad < $1.userScaledLoad }) else {
            return nil
        }
        let trimp = pick.userScaledLoad
        guard trimp > 0 else { return nil }
        return WorkoutDescriptor(
            typeLabel: typeLabel(for: pick.workoutType),
            durationMinutes: max(1, Int(pick.durationMinutes.rounded())),
            loadLevel: TrainingLoadBands.level(of: trimp),
            trimp: trimp
        )
    }

    /// Map the WorkoutSummary's stored type string to a single-word everyday
    /// label. Keeps narrative copy short — "Cycling" reads as a noun, "ride"
    /// composes naturally into "60-min ride (moderate load)."
    private static func typeLabel(for raw: String) -> String {
        switch raw {
        case "Running": return "run"
        case "Cycling": return "ride"
        case "Swimming": return "swim"
        case "Strength": return "strength session"
        case "HIIT": return "HIIT session"
        case "Yoga": return "yoga session"
        case "Walking": return "walk"
        case "Hiking": return "hike"
        case "Rowing": return "row"
        case "Cross Training": return "cross-training session"
        case "Elliptical": return "elliptical session"
        case "Stairs": return "stair workout"
        default: return "workout"
        }
    }
}

/// `WorkoutDescriptor`'s English identifiers in `NarrativeLanguage`.
enum WorkoutDescriptorCopy {
    /// A load band as a noun phrase: "light load", "moderate load".
    static func load(_ level: TrainingLoadBands.Level) -> String {
        switch level {
        case .light: String(localized: "light load", bundle: NarrativeLanguage.bundle)
        case .moderate: String(localized: "moderate load", bundle: NarrativeLanguage.bundle)
        case .heavy: String(localized: "heavy load", bundle: NarrativeLanguage.bundle)
        case .veryHeavy: String(localized: "very heavy load", bundle: NarrativeLanguage.bundle)
        }
    }

    static func activity(_ label: String) -> String {
        commonType(label) ?? sessionType(label) ?? String(localized: "workout", bundle: NarrativeLanguage.bundle)
    }

    private static func commonType(_ label: String) -> String? {
        switch label {
        case "run": String(localized: "run", bundle: NarrativeLanguage.bundle)
        case "ride": String(localized: "ride", bundle: NarrativeLanguage.bundle)
        case "swim": String(localized: "swim", bundle: NarrativeLanguage.bundle)
        case "walk": String(localized: "walk", bundle: NarrativeLanguage.bundle)
        case "hike": String(localized: "hike", bundle: NarrativeLanguage.bundle)
        case "row": String(localized: "row", bundle: NarrativeLanguage.bundle)
        default: nil
        }
    }

    private static func sessionType(_ label: String) -> String? {
        switch label {
        case "strength session": String(localized: "strength session", bundle: NarrativeLanguage.bundle)
        case "HIIT session": String(localized: "HIIT session", bundle: NarrativeLanguage.bundle)
        case "yoga session": String(localized: "yoga session", bundle: NarrativeLanguage.bundle)
        case "cross-training session": String(localized: "cross-training session", bundle: NarrativeLanguage.bundle)
        case "elliptical session": String(localized: "elliptical session", bundle: NarrativeLanguage.bundle)
        case "stair workout": String(localized: "stair workout", bundle: NarrativeLanguage.bundle)
        default: nil
        }
    }
}
