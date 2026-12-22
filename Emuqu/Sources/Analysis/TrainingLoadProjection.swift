// Forward-looking training load: the post-finalize ATL/CTL/TSB Banister model extended
// into a "what does tomorrow look like?" surface for the AI coach, so it can answer
// "should I push tomorrow or take it easy?" with numbers instead of guessing from
// today's score alone.

import Foundation

enum TrainingLoadProjection {
    /// One day of the projected trajectory.
    struct Day: Equatable {
        let daysFromNow: Int
        let atl: Double
        let ctl: Double
        var tsb: Double { ctl - atl }
    }

    /// Project ATL / CTL / TSB forward `horizon` days assuming the
    /// user adds `dailyTrimp` of training load each day. Banister
    /// EWMA decay constants: ATL τ=7d, CTL τ=42d.
    ///
    /// A `dailyTrimp = 0` projection is the "rest week" forecast —
    /// shows how fast freshness recovers without further work. The
    /// `dailyTrimp = todayTrimp` projection shows "if I keep doing
    /// this every day, where do I end up?".
    static func project(
        startingATL: Double,
        startingCTL: Double,
        dailyTrimp: Double,
        horizonDays: Int = 7
    ) -> [Day] {
        // The same exact-EWMA day step the live and historical load use
        // (`TrainingLoadSeries.Point.stepped`), so the projection extends the
        // very ATL/CTL it is seeded from.
        var point = TrainingLoadSeries.Point(atl: startingATL, ctl: startingCTL)
        var days: [Day] = []
        for offset in 1 ... max(1, horizonDays) {
            point = point.stepped(load: dailyTrimp)
            days.append(Day(daysFromNow: offset, atl: point.atl, ctl: point.ctl))
        }
        return days
    }

    /// Days until TSB returns to ≥ 0 (freshness restored) given a
    /// `dailyTrimp = 0` rest pattern. 0 when already fresh; nil when
    /// the user is so deeply fatigued that recovery would take >30
    /// days (signal: take a real off-week).
    static func daysUntilFresh(currentATL: Double, currentCTL: Double) -> Int? {
        guard currentATL > currentCTL else { return 0 }
        let projection = project(
            startingATL: currentATL,
            startingCTL: currentCTL,
            dailyTrimp: 0,
            horizonDays: 30
        )
        return projection.first { $0.tsb >= 0 }?.daysFromNow
    }

    /// Days at the given daily TRIMP load until ATL
    /// converges within `gapTrimp` units of CTL (i.e. |ATL - CTL| ≤
    /// gap). Used by the AI tool that answers "how long at this
    /// volume until I'm in the adaptive zone?". When the user is
    /// already inside the gap, returns 0. Returns nil if the gap is
    /// never reached within `horizonDays` (signal that the chosen
    /// daily load is unsustainable at the user's current fitness —
    /// ATL outruns CTL forever).
    static func daysUntilATLConverges(
        currentATL: Double,
        currentCTL: Double,
        dailyTrimp: Double,
        gapTrimp: Double,
        horizonDays: Int = 60
    ) -> Int? {
        if abs(currentATL - currentCTL) <= gapTrimp { return 0 }
        let projection = project(
            startingATL: currentATL,
            startingCTL: currentCTL,
            dailyTrimp: dailyTrimp,
            horizonDays: horizonDays
        )
        return projection.first { abs($0.atl - $0.ctl) <= gapTrimp }?.daysFromNow
    }
}
