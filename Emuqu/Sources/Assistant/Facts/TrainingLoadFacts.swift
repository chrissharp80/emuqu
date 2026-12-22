// The training.load.* namespace: CTL, ATL, TSB, ACWR and TRIMP, now and by
// date, and the trajectory.

import Foundation

struct TrainingLoadNamespace: FactNamespaceResolver {
    let namespace = "training"
    let services: FactServices
    let archive: FactArchive
    let settings: @Sendable () -> UserSettings

    /// The live load the Dashboard shows, from `TrainingLoadRegistry.live(from:)`:
    /// the metrics cache's `snapshot()` (`cache.current`) first, and the
    /// daily-series sample for today only when that is missing (cold cache).
    /// Nil when neither exists; there is no per-session fallback.
    func liveOrCached() -> TrainingLoadState? {
        // Route through `TrainingLoadRegistry.live(from:)`.
        // The registry is the single source of truth for any "live"
        // training-load read across the app — dashboard card, AI live
        // block, AI atomic tools (this function), Load & Trajectory
        // numbers. See TrainingLoadRegistry.swift's header for the
        // surface→source map. Don't give this function its own
        // fallback chain: a local copy drifts from the dashboard's.
        guard let load = services.trainingMetrics.liveLoad else {
            return nil
        }
        return TrainingLoadState(atl: load.atl, ctl: load.ctl, tsb: load.tsb, acwr: load.acwr)
    }

    /// Availability for historical training tools. Reads the
    /// `TrainingMetricsCache`'s cached range — available once the cache
    /// has been refreshed at least once (app foreground, dashboard open).
    func historicalAvailability() -> Availability {
        guard let range = services.trainingMetrics.dataAvailabilityRange else {
            return .unavailable
        }
        return Availability(hasData: true, validRange: range, lastUpdated: range.upperBound)
    }

    /// Sample → record helper. Snake-case keys match the scheme used by
    /// session/sleep/hrv records for consistency.
    private static func loadRecord(for sample: TrainingMetricsCache.DaySample) -> FactValue {
        .record([
            "date": .date(sample.date),
            "atl": .double(sample.atl),
            "ctl": .double(sample.ctl),
            "tsb": .double(sample.tsb),
            "acwr": sample.ctl > 0 ? .double(sample.atl / sample.ctl) : .missing(reason: .notYetComputed, detail: "ctl=0"),
            "trimp_that_day": .double(sample.trimp)
        ])
    }

    var entries: [FactEntry] {
        snapshotEntries + projectionEntries
    }

    /// Current and historical load: CTL, ATL, TSB, ACWR and the rollups.
    private var snapshotEntries: [FactEntry] {
        [
            [trainingTrajectoryEntry],
            trainingLoadEntries
        ]
        .flatMap { $0 }
    }

    private var trainingLoadEntries: [FactEntry] {
        [
            trainingLoadCurrentEntries,
            trainingLoadByDateEntries
        ]
        .flatMap { $0 }
    }

    // --- Current point values ---
    // Descriptions call these LIVE / CURRENT and the canonical answer for
    // "today's CTL/ATL/TSB", so the model quotes one source instead of
    // mixing them with workout-start or forecast values in one conversation.
    private var trainingLoadCurrentEntries: [FactEntry] {
        [
            trainingLoadCtlEntry,
            trainingLoadAtlEntry,
            trainingLoadTsbEntry,
            trainingLoadAcwrEntry,
            trainingLoadByDateDateEntry,
            trainingLoadRecentPeriodEntry
        ]
    }

    // --- Per-day scalar pulls, for when the model needs one value, not the full record ---
    private var trainingLoadByDateEntries: [FactEntry] {
        [
            trainingLoadCtlByDateDateEntry,
            trainingLoadAtlByDateDateEntry,
            trainingLoadTsbByDateDateEntry,
            trainingLoadTrimpByDateDateEntry,
            trainingLoadBySportPeriodEntry
        ]
    }

    private var trainingTrajectoryEntry: FactEntry {
        .fixed(
            key: "training.trajectory",
            description: """
            Where the user's fitness is HEADED — the Load & Trajectory verdict the app's dedicated screen shows. trajectory: building / maintaining / detraining / highStrain / rapidIncrease / peaking / comeback / overreach / buildingBaseline \
            (trajectory_label is the human phrasing). Plus ramp_band + ramp_rate_ctl_per_week (weekly CTL slope), form_descriptor / form_word (Fresh / Held / Working / Tired / VeryTired, from TSB), monotony + strain (Foster — high monotony \
            = little day-to-day variation in load; describe it as that, not as a risk), current_ctl / current_atl / current_tsb (live), and verdict_as_of — the day the verdict is anchored on, which is the last stored day (not today) until the \
            daily series refreshes. Use for 'am I building or detraining?', 'what's my form?', 'is my training too monotonous?'.
            """,
            valueType: "Record",
            availability: { self.historicalAvailability() },
            resolve: { self.trajectoryRecord() }
        )
    }

    private var trainingLoadCtlEntry: FactEntry {
        .fixed(key: "training.load.ctl", description: """
        Chronic training load — 42-day exponentially-weighted average of daily training load (power-based TSS where a session has it, else heart-rate TSS/TRIMP; fitness proxy). LIVE / CURRENT value — exactly what the user sees on their \
        Dashboard right now. `workout.live.today_readiness.ctl` returns this SAME live value (they \
        can't disagree). Canonical answer for 'what's my CTL'.
        """, valueType: "Double") {
            .from(self.liveOrCached()?.ctl)
        }
    }

    private var trainingLoadAtlEntry: FactEntry {
        .fixed(key: "training.load.atl", description: """
        Acute training load — 7-day EWMA (fatigue proxy). LIVE / CURRENT value — exactly what the user sees on their Dashboard right now. `workout.live.today_readiness.atl` returns this SAME live value (they can't disagree). Canonical answer \
        for 'what's my ATL'.
        """, valueType: "Double") {
            .from(self.liveOrCached()?.atl)
        }
    }

    private var trainingLoadTsbEntry: FactEntry {
        .fixed(key: "training.load.tsb", description: """
        Training-load balance (form, CTL − ATL). Positive = fresh, negative = fatigued. LIVE / CURRENT value — this is EXACTLY the TSB the user sees on their Dashboard right now, and THE canonical answer for 'what's my TSB' / 'right now' / 'today'. \
        `workout.live.today_readiness.tsb` returns this same live value (they can't disagree). CRITICAL: never answer a current-TSB question with a FORECAST (`projected_tsb_tomorrow_steady_state`), a workout-start value (`starting_tsb`), or an \
        end-of-workout estimate (`final_tsb`) — those are projections/snapshots, NOT the current number, and quoting one as 'current' is the exact bug that made TSB swing between turns.
        """, valueType: "Double") {
            guard let live = self.liveOrCached() else {
                return .missing(reason: .notRecorded, detail: "no training metrics yet — first load happens after app foreground")
            }
            return .double(live.tsb)
        }
    }

    private var trainingLoadAcwrEntry: FactEntry {
        .fixed(key: "training.load.acwr", description: """
        Acute-to-chronic workload ratio — ATL ÷ CTL. <0.8 below your usual range, 0.8-1.0 maintenance, 1.0-1.3 in range, 1.3-1.5 above your usual range, >1.5 sharp increase \
        — the same bands and labels the Training Load screen shows; descriptive, not an injury-risk prediction. LIVE / CURRENT value; matches the Dashboard.
        """, valueType: "Double") {
            .from(self.liveOrCached()?.acwr)
        }
    }

    // --- Historical lookups (cached daily series) ---
    private var trainingLoadByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "training.load.by_date($date)",
            paramExample: "2026-03-15",
            description: """
                Training load (atl, ctl, tsb, acwr, and that day's training load in the `trimp_that_day` field — the power-aware load CTL/ATL use) AS OF a specific local date. Returns the values the dashboard would have shown on that date. Horizon: last \
                ~400 days (year-over-year queries supported).
                """,
            availability: { self.historicalAvailability() },
            resolve: { param, _ in
                guard let date = FactLocalDay.formatter().date(from: param) else {
                    return .missing(reason: .invalidParameter, detail: "expected yyyy-MM-dd, got '\(param)'")
                }
                guard let sample = services.trainingMetrics.day(date) else {
                    return .missing(reason: .outOfRange, detail: "no training sample for \(param) — outside cached window or pre-data")
                }
                return Self.loadRecord(for: sample)
            }
        )
    }

    private var trainingLoadRecentPeriodEntry: FactEntry {
        .parameterized(
            pattern: "training.load.recent($period)",
            paramExample: "last_30d",
            description: """
            Daily training-load series over a recent period. Each item is a record with date, atl, ctl, tsb, acwr, and that day's training load in the `trimp_that_day` field (the power-aware load CTL/ATL use). Most recent first. Periods: last_7d / \
            last_14d / last_30d / last_90d / last_180d / last_365d / all_time. \
            Use for 'how has my CTL trended?' / 'was I fitter last month?' / 'year-over-year?'.
            """,
            availability: { self.historicalAvailability() },
            resolve: { param, _ in
                guard let interval = PeriodParser.interval(for: param, now: services.now) else {
                    return .missing(reason: .invalidParameter, detail: "unknown period '\(param)' — accepts 7d/14d/30d/60d/90d/180d/365d, last_week/this_week, last_month, last_quarter, last_year, all_time")
                }
                let samples = loadSamples(in: interval)
                guard !samples.isEmpty else {
                    return .missing(reason: .notRecorded, detail: "no daily samples in period — cache may be cold")
                }
                return .list(samples.map { Self.loadRecord(for: $0) })
            }
        )
    }

    /// Cached daily load samples inside `interval`, newest first.
    private func loadSamples(in interval: DateInterval) -> [TrainingMetricsCache.DaySample] {
        services.trainingMetrics.days(since: interval.start).filter { interval.containsBeforeEnd($0.date) }
    }

    private var trainingLoadCtlByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "training.load.ctl.by_date($date)",
            paramExample: "2026-03-15",
            description: "CTL (chronic training load, fitness proxy) on a specific historical date.",
            availability: { self.historicalAvailability() },
            resolve: { param, _ in
                guard let sample = sampleOnDate(param) else {
                    return .missing(reason: .outOfRange, detail: "no training sample for \(param)")
                }
                return .double(sample.ctl)
            }
        )
    }

    private var trainingLoadAtlByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "training.load.atl.by_date($date)",
            paramExample: "2026-03-15",
            description: "ATL (acute training load, fatigue proxy) on a specific historical date.",
            availability: { self.historicalAvailability() },
            resolve: { param, _ in
                guard let sample = sampleOnDate(param) else {
                    return .missing(reason: .outOfRange, detail: "no training sample for \(param)")
                }
                return .double(sample.atl)
            }
        )
    }

    private var trainingLoadTsbByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "training.load.tsb.by_date($date)",
            paramExample: "2026-03-15",
            description: "TSB (CTL − ATL, freshness) on a specific historical date.",
            availability: { self.historicalAvailability() },
            resolve: { param, _ in
                guard let sample = sampleOnDate(param) else {
                    return .missing(reason: .outOfRange, detail: "no training sample for \(param)")
                }
                return .double(sample.tsb)
            }
        )
    }

    private var trainingLoadTrimpByDateDateEntry: FactEntry {
        .parameterized(
            pattern: "training.load.trimp.by_date($date)",
            paramExample: "2026-03-15",
            description: "Total training load on a specific historical date (sum across all workouts that day) — the power-aware load CTL/ATL use, which the dashboard labels LOAD; not raw heart-rate TRIMP.",
            availability: { self.historicalAvailability() },
            resolve: { param, _ in
                guard let sample = sampleOnDate(param) else {
                    return .missing(reason: .outOfRange, detail: "no training sample for \(param)")
                }
                return .double(sample.trimp)
            }
        )
    }

    // --- Training load by sport over a period ---
    private var trainingLoadBySportPeriodEntry: FactEntry {
        .parameterized(
            pattern: "training.load.by_sport($period)",
            paramExample: "last_30d",
            description: """
            Training load breakdown by sport type (walking, running, cycling, etc.) over the period, from the app's own recordings. Returns a record keyed by sport name with load totals on the TSS scale, each workout counted by \
            the same power-first load CTL/ATL use. CTL/ATL and the weekly totals also include HealthKit-only workouts, so these need not sum to them. Period accepts last_7d / last_14d / last_30d / last_90d / last_180d / last_365d / all_time.
            """,
            availability: { Availability(hasData: true, validRange: nil, lastUpdated: nil) },
            resolve: { param, _ in self.resolveTrainingLoadBySportPeriod(param) }
        )
    }

    private func resolveTrainingLoadBySportPeriod(_ param: String) -> FactValue {
        guard let interval = PeriodParser.interval(for: param, now: services.now) else {
            return .missing(reason: .invalidParameter, detail: "unknown period '\(param)' — accepts 7d/14d/30d/60d/90d/180d/365d, last_week/this_week, last_month, last_quarter, last_year, all_time")
        }
        let entries = self.archive.entries
            .filter { $0.sessionType == .workout && interval.containsBeforeEnd($0.date) }
        let sessions = entries.compactMap { self.archive.retrieveLightweightOrLog($0.sessionId) }
        var totals: [String: Double] = [:]
        for s in sessions {
            guard let meta = s.workoutMetadata,
                  let load = meta.preferredTrainingLoad(ftp: .current(settings()), heartRate: WorkoutLoadRestingHR.anchors)
            else { continue }
            totals[meta.sport.displayName, default: 0] += load.value
        }
        guard !totals.isEmpty else {
            return .missing(reason: .notRecorded, detail: "no load-bearing workouts in period")
        }
        return .record(totals.mapValues { .double($0) })
    }

    /// Parse "yyyy-MM-dd" and look up the corresponding TrainingMetricsCache
    /// sample. Wrapped for reuse by the per-scalar by_date facts above.
    private func sampleOnDate(_ iso: String) -> TrainingMetricsCache.DaySample? {
        guard let date = FactLocalDay.formatter().date(from: iso) else { return nil }
        return services.trainingMetrics.day(date)
    }
}
