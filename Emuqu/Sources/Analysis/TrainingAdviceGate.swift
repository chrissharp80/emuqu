import Foundation

/// The one decision on how hard today's training advice may go. Every advice
/// surface asks it before it words a recommendation: the morning steps, the
/// recovery card message, the score detail's "What to do today", the workout
/// report's prescription tier, the Training Readiness card and Flo's context.
///
/// Recovery says whether the body is ready; the training load says whether it
/// is still absorbing recent work. A strong morning never cancels a load
/// reason, because HRV describes today and the load describes the past weeks.
///
/// Load rules, from the app's cited sources and Help:
/// - Acute:chronic ratio above 1.5 is a sharp increase over the usual range,
///   where "an easier session helps your body absorb the work" (Help, ACWR
///   Training Zones). 1.3–1.5 is above the usual range: normal training, but
///   no "go hard". The ratio counts only once the chronic load reaches the
///   level at which the readiness model trusts it (`ctlThreshold`); below
///   that one walk swings it.
/// - Training-load balance (CTL − ATL) below −15 is heavy accumulated
///   fatigue, an easier session whatever the ratio. The line is the
///   trajectory's high-strain line (`TrajectoryVerdict.deepFatigueOverreachTSB`,
///   the Working → Tired form boundary), so the advice and the trajectory chip
///   change together.
/// - The Foster (1998) monotony warning (`FosterMonotonyWarning`, the rule
///   Load & Trajectory and the Training Load screen use) holds the push: a
///   heavy week of very same-y training is the accumulated-fatigue pattern.
/// - Training since today's morning reading that pulled readiness down (the
///   Dashboard's "let it absorb", `LiveReadiness.forReading`) holds
///   the push: the day's session is done, and the morning's recovery does not
///   ask for another.
enum TrainingAdviceGate {
    /// The training-load inputs the gate reads. A missing value never blocks,
    /// except that a missing chronic load leaves the ratio unqualified.
    struct Load: Sendable, Equatable {
        var acwr: Double?
        var ctl: Double?
        var tsb: Double?
        /// Foster monotony and strain of the last seven days.
        var monotony: Double?
        var strain: Double?
        /// Training since the morning reading pulled readiness down. Only a
        /// live load read for a reading carries it.
        var trainedSinceReading = false
        /// The morning score's own breakdown holds a hard day back
        /// (`ScoreBreakdownCopy.holdsBackHardDay`). Not a load reason: only
        /// `allowsPush` reads it.
        var scoreHoldsPush = false
    }

    /// How far the load lets today's advice go, mildest first. Callers
    /// compare levels for equality only.
    enum LoadLevel: Int, Sendable {
        /// Nothing in the load argues against a hard day.
        case clear
        /// Normal training is fine; no "go hard".
        case holdPush
        /// An easier session helps the body absorb the work.
        case easier
    }

    /// Why the load holds the advice back, for the surfaces that explain it.
    enum Reason: Sendable, Equatable {
        case sharpIncrease
        case heavyFatigue
        case aboveUsual
        case monotonous
        /// Today's training since the reading pulled readiness down.
        case trainedSinceReading
    }

    struct Assessment: Sendable, Equatable {
        let level: LoadLevel
        let reasons: [Reason]

        static let clear = Assessment(level: .clear, reasons: [])
    }

    /// TSB below this is heavy accumulated fatigue.
    static let heavyFatigueTSB = TrajectoryVerdict.deepFatigueOverreachTSB

    // MARK: - Decision

    static func assess(_ load: Load?) -> Assessment {
        guard let load else { return .clear }
        let reasons = ratioReasons(load) + fatigueReasons(load) + monotonyReasons(load)
            + (load.trainedSinceReading ? [.trainedSinceReading] : [])
        let level: LoadLevel = reasons.contains { $0 == .sharpIncrease || $0 == .heavyFatigue }
            ? .easier
            : (reasons.isEmpty ? .clear : .holdPush)
        return Assessment(level: level, reasons: reasons)
    }

    static func level(_ load: Load?) -> LoadLevel {
        assess(load).level
    }

    /// The highest advice the morning allows: a hard day needs a well-recovered
    /// score (`scoreWellRecovered`) whose breakdown does not hold it back, and
    /// a clear load.
    static func allowsPush(recoveryScore: Double, load: Load?) -> Bool {
        recoveryScore >= HRVThresholds.scoreWellRecovered && level(load) == .clear && load?.scoreHoldsPush != true
    }

    /// `allowsPush` with the score's breakdown given apart from the load, for
    /// the lines that offer a hard day on an Excellent score.
    static func allowsHardDay(recoveryScore: Double, breakdown: RecoveryScoreCalculator.ScoreBreakdown?, load: Load?) -> Bool {
        allowsPush(recoveryScore: recoveryScore, load: load) && breakdown.map(ScoreBreakdownCopy.holdsBackHardDay) != true
    }

    /// A chronic load under `ctlThreshold` makes the ratio noise; a caller
    /// that has the ratio but not the chronic load gets the ratio read as is.
    private static func ratioReasons(_ load: Load) -> [Reason] {
        guard let acwr = load.acwr, acwr.isFinite,
              (load.ctl ?? .infinity) >= RecoveryScoreConstants.Readiness.ctlThreshold
        else { return [] }
        switch ACWRBand(ratio: acwr) {
        case .sharpIncrease: return [.sharpIncrease]
        case .aboveUsual: return [.aboveUsual]
        case .belowUsual, .maintenance, .inRange: return []
        }
    }

    private static func fatigueReasons(_ load: Load) -> [Reason] {
        guard let tsb = load.tsb, tsb.isFinite, tsb < heavyFatigueTSB else { return [] }
        return [.heavyFatigue]
    }

    private static func monotonyReasons(_ load: Load) -> [Reason] {
        guard let monotony = load.monotony, let strain = load.strain,
              FosterMonotonyWarning.isRaised((monotony: monotony, strain: strain))
        else { return [] }
        return [.monotonous]
    }
}

// MARK: - Building the load from each source

extension TrainingAdviceGate.Load {
    /// The live load every "right now" surface reads.
    init(live: TrainingLoadRegistry.TrainingLoad) {
        self.init(
            acwr: live.acwr, ctl: live.ctl, tsb: live.tsb, monotony: live.monotony, strain: live.strain,
            trainedSinceReading: live.trainedSinceReading
        )
    }

    /// A session's frozen training context, for advice about that morning.
    /// The context stores no daily TRIMP, so it carries no Foster monotony or
    /// strain and can never raise `.monotonous`, which a live load for the
    /// same week may.
    init(context: TrainingContext) {
        self.init(acwr: context.acuteChronicRatio, ctl: context.ctl, tsb: context.tsb, monotony: nil, strain: nil)
    }

    /// The full metrics, which carry the daily TRIMP Foster monotony needs.
    init(metrics: TrainingMetrics, referenceDate: Date = Date()) {
        let foster = RecoveryScoreCalculator.fosterMonotonyStrain(dailyTrimp: metrics.dailyTrimp, referenceDate: referenceDate)
        self.init(
            acwr: metrics.acuteChronicRatio, ctl: metrics.ctl, tsb: metrics.tsb,
            monotony: foster?.monotony, strain: foster?.strain
        )
    }

    /// The load advice about `session` goes by: `live` when it applies to
    /// the session, else the load frozen with it.
    static func about(_ session: HRVSession, live: TrainingLoadRegistry.TrainingLoad?) -> Self? {
        preferring(
            live: live.flatMap { $0.applies(to: session) ? $0 : nil },
            frozen: session.trainingSnapshot ?? session.analysisResult?.trainingContext
        ).holding(for: session.scoreBreakdown)
    }

    /// Live first, the frozen context when the live cache is cold.
    static func preferring(live: TrainingLoadRegistry.TrainingLoad?, frozen: TrainingContext?) -> Self? {
        if let live { return Self(live: live) }
        return frozen.map { Self(context: $0) }
    }
}

extension TrainingAdviceGate.Load? {
    /// This load with the score breakdown's say on a hard day. A breakdown
    /// that holds one back does so with no load to read too.
    func holding(for breakdown: RecoveryScoreCalculator.ScoreBreakdown?) -> Self {
        guard let breakdown, ScoreBreakdownCopy.holdsBackHardDay(breakdown) else { return self }
        var load = self ?? TrainingAdviceGate.Load()
        load.scoreHoldsPush = true
        return load
    }
}

extension TrainingAdviceGate.Load {
    /// The load without today's training since the reading, for advice about
    /// tomorrow and for the state of the past weeks.
    var beyondToday: Self {
        var load = self
        load.trainedSinceReading = false
        return load
    }
}

// MARK: - Copy

extension TrainingAdviceGate.Assessment {
    /// One sentence naming the load reason that matters most, in `bundle`'s
    /// language. Nil when the load is clear. An easier day from a sharp ratio
    /// increase names the load; one from heavy fatigue alone names the
    /// fatigue, since the ratio may be within the usual range.
    func reasonLine(bundle: Bundle) -> String? {
        if level == .easier {
            return reasons.contains(.sharpIncrease)
                ? String(localized: "Recent load is above your usual range — a lighter session helps you absorb the work.", bundle: bundle)
                : String(localized: "Carrying significant fatigue — consider a lighter session", bundle: bundle)
        }
        if reasons.contains(.trainedSinceReading) {
            return String(localized: "Training since this morning's reading is still settling — let it absorb.", bundle: bundle)
        }
        if reasons.contains(.aboveUsual) {
            return String(localized: "Recent load is above average — listen to your body.", bundle: bundle)
        }
        if reasons.contains(.monotonous) {
            return String(localized: "Your training has been unusually similar day-to-day this week", bundle: bundle)
        }
        return nil
    }
}
