// The training snapshot frozen with an HRV reading: ATL, CTL, TSB and the
// previous day's load as recorded, and how it is built from a training load.

import Foundation

/// Training context snapshot - captured at time of HRV recording
/// Stores ATL/CTL/TSB so historical reports show training state from that day
///
/// The load figures are stored as recorded, on the scale they were recorded
/// on (`loadScale`), and read on the TSS scale every band, blend and display
/// uses (`atl`, `ctl`, `tsb`, `yesterdayLoad`). A snapshot frozen before
/// every load moved to the TSS scale carries no `loadScale` and is on
/// Banister's TRIMP scale; it is placed on the TSS scale when read, through
/// the hrTSS rule at the current anchors (`HeartRateAnchors.tss`), and never
/// rewritten.
struct TrainingContext: Codable, Sendable {
    /// The scale a snapshot's load figures were recorded on.
    enum LoadScale: String, Codable, Sendable {
        /// Banister TRIMP, the scale of every snapshot frozen before the
        /// TSS scale; what a snapshot without a stamp is on.
        case trimp
        /// TSS (100 = one hour at threshold).
        case tss
    }

    /// ATL as recorded, on `scale`.
    let recordedATL: Double
    /// CTL as recorded, on `scale`.
    let recordedCTL: Double
    /// TSB as recorded, on `scale`.
    let recordedTSB: Double
    /// The load of the day before this reading as recorded, on `scale`.
    let recordedYesterdayLoad: Double
    /// VO2max at time of recording (user override or HealthKit)
    var vo2Max: Double?
    /// Days since last hard workout
    let daysSinceHardWorkout: Int?
    /// The five most recent workouts of the training load's list (its last
    /// 14 days), for context
    let recentWorkouts: [WorkoutSnapshot]?
    /// The scale the figures were recorded on; nil on a snapshot frozen
    /// before the stamp existed, which is on the TRIMP scale.
    let loadScale: LoadScale?

    private enum CodingKeys: String, CodingKey {
        case recordedATL = "atl", recordedCTL = "ctl", recordedTSB = "tsb"
        case recordedYesterdayLoad = "yesterdayTrimp"
        case vo2Max, daysSinceHardWorkout, recentWorkouts, loadScale
    }

    /// The figures on `loadScale`; a context built now is on the TSS scale.
    init(
        atl: Double, ctl: Double, tsb: Double, yesterdayTrimp: Double, vo2Max: Double?,
        daysSinceHardWorkout: Int?, recentWorkouts: [WorkoutSnapshot]?, loadScale: LoadScale? = .tss
    ) {
        recordedATL = atl
        recordedCTL = ctl
        recordedTSB = tsb
        recordedYesterdayLoad = yesterdayTrimp
        self.vo2Max = vo2Max
        self.daysSinceHardWorkout = daysSinceHardWorkout
        self.recentWorkouts = recentWorkouts
        self.loadScale = loadScale
    }

    /// Acute:Chronic Ratio (injury risk indicator)
    var acuteChronicRatio: Double? {
        guard ctl > 0 else { return nil }
        return atl / ctl
    }

    /// Create a TrainingContext snapshot from a TrainingLoad
    /// - Parameters:
    ///   - load: The training load data from HealthKit
    ///   - referenceDate: Anchor date for "yesterday" TRIMP lookup.
    ///     For live sessions this is now; for historical sessions pass the session's end date.
    init?(from load: HealthKitManager.TrainingLoad, relativeTo referenceDate: Date = Date()) {
        guard let metrics = load.metrics else { return nil }

        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: referenceDate))
        let yesterdayTrimp = yesterday.flatMap { metrics.dailyTrimp[$0] } ?? 0

        let snapshots = Self.snapshots(of: load)
        let safe = Self.sanitized(metrics)
        recordedATL = safe.atl
        recordedCTL = safe.ctl
        recordedTSB = safe.tsb
        recordedYesterdayLoad = yesterdayTrimp
        vo2Max = load.vo2Max
        daysSinceHardWorkout = load.daysSinceHardWorkout
        recentWorkouts = snapshots.isEmpty ? nil : snapshots
        loadScale = .tss
    }

    /// Sanitize against NaN/Inf at the source. This is the ONE
    /// place a training snapshot is built from computed PMC metrics, and a
    /// non-finite atl/ctl here would be frozen straight into a session's
    /// trainingSnapshot. Downstream
    /// scoring heals it and swallows NaN, but a persisted NaN pollutes the
    /// stored snapshot, the reanalyze diff, and any future consumer. Clamp
    /// to finite here so the corruption can never leave the initializer.
    ///
    /// TSB is definitionally ctl − atl; if the computed value is non-finite,
    /// derive it from the sanitized components rather than storing NaN.
    private static func sanitized(
        _ metrics: TrainingMetrics
    ) -> (atl: Double, ctl: Double, tsb: Double) {
        let safeAtl = metrics.atl.isFinite ? metrics.atl : 0
        let safeCtl = metrics.ctl.isFinite ? metrics.ctl : 0
        let safeTsb = metrics.tsb.isFinite ? metrics.tsb : (safeCtl - safeAtl)
        return (safeAtl, safeCtl, safeTsb)
    }

    /// The five most recent workouts, flattened to the fields a snapshot keeps.
    private static func snapshots(of load: HealthKitManager.TrainingLoad) -> [WorkoutSnapshot] {
        load.recentWorkouts.prefix(5).map { workout in
            WorkoutSnapshot(
                date: workout.date,
                type: workout.typeDescription,
                durationMinutes: workout.durationMinutes,
                trimp: workout.userScaledLoad
            )
        }
    }

}
