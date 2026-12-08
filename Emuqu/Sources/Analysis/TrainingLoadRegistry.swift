import Foundation

/// Canonical source-of-truth map for training-load values (ATL / CTL /
/// TSB / ACWR / today's TRIMP) across the entire app.
///
/// # The problem this exists to solve
///
/// The same physical concept ("user's current CTL") is readable from
/// four distinct places in the codebase:
///
/// 1. `TrainingMetricsCache.current` — set by
///    `HealthKitManager.calculateTrainingMetrics(...)`; live in-memory.
/// 2. `TrainingMetricsCache.dailySeries[today]` — Banister EWMA replay
///    over a 400-day window; same data via a different code path.
/// 3. `HRVSession.trainingSnapshot` — `TrainingContext` frozen at
///    session acceptance with `forMorningReading: true`. Does NOT
///    include today's TRIMP. Persisted on the session file forever.
/// 4. `HRVSession.analysisResult.trainingContext` — also frozen at
///    session acceptance via the same path.
///
/// Surfaces that read different sources without coordination disagree:
/// a live dashboard after a walk (CTL 36.4 / ATL 61.2 / TSB −24.8) beside
/// a morning snapshot frozen before it (CTL 30 / ATL 61 / TSB −30), with
/// an AI answer stale by up to the cache-TTL window. Without saying which
/// moment each value comes from, all three read as wrong.
///
/// # What this registry does
///
/// Three guarantees:
///
/// 1. **One accessor per intent.** A surface that shows "right now"
///    reads `live()`; a one-shot capture (a report) reads
///    `liveRefreshed()`, which refreshes first. Which underlying store
///    to consult lives here, not at the call site. Per-session frozen
///    values are read from the session's own `trainingSnapshot`, and
///    past days from `TrainingMetricsCache.sampleOn(date:)`.
///
/// 2. **Provenance attached to every value.** `TrainingLoad` carries
///    a `Provenance` tag identifying its source and the `asOf:` date
///    the number was computed (`TrainingMetricsCache.computedAt`). The AI
///    facts bake the "as of HH:MM" into the value (see the table); the
///    Holistic Daily Report draws `TrainingLoad.disclosure` in its header,
///    and no other screen or report draws it.
///
/// 3. **Documented surface→source map.** The table below is the
///    contract. Adding a new surface that displays training load is
///    a code review checklist item: pick a row, route through the
///    registry, render with disclosure where appropriate.
///
/// # Surface → source map (canonical)
///
/// | Surface                              | Intent                  | Accessor                                | Disclosure |
/// |--------------------------------------|-------------------------|-----------------------------------------|------------|
/// | Dashboard Load card                  | live now                | `live()`                                | none (live by definition) |
/// | Dashboard Load chip + verdict        | live now                | `live()`                                | none |
/// | Load & Trajectory page numbers       | live now                | `live()`                                | none |
/// | AI `training.load.ctl/atl/tsb/acwr`  | live now                | `live()`                                | "as of HH:MM" baked into the value |
/// | AI `dashboardLoadSnapshot` block     | live now                | `live()`                                | "as of HH:MM" inline in the block |
/// | AI `workout.live.today_readiness`    | live ATL/CTL/TSB +      | `live()`                                | (recovery_score + training_readiness fields are frozen by separate contract) |
/// |                                      | frozen morning readiness|                                         |            |
/// | AI `training.load.by_date(yyyy-mm-dd)`| historical day          | `TrainingMetricsCache.sampleOn(date:)`  | day stamp baked in |
/// | Workout post-summary card            | live now                | `live()`                                | none |
/// | Recovery Score Detail                | live for the Dashboard's night, else frozen | `live(from:reading:)`, the session's `trainingSnapshot` | none |
/// | Holistic Daily Report (Flo report)   | captured at render      | `liveRefreshed()`                       | `disclosure` in the header |
/// | PDF Reports (overnight, workout)     | captured at render      | `liveRefreshed()`                       | none drawn |
///
/// # Invalidation contract
///
/// `TrainingMetricsCache` invalidates on a `.flowRecoveryArchiveChanged`
/// notification whose archive write changed the set of archived workouts
/// (`invalidateIfWorkoutsChanged`); an HRV-only write does not invalidate.
/// So the next `live()` read after a workout add, edit or delete triggers a
/// real HealthKit refresh + EWMA replay. A change only HealthKit can show
/// (another app's workout, a new Apple resting HR) is picked up once the
/// result is older than `unchangedMaxAgeSec`. The fast-exit gate in
/// `refresh()` still protects the AI send path from per-turn HK
/// fetches when nothing has changed since the last refresh.
///
/// Frozen values are immutable by definition — once a session is
/// accepted, its `trainingSnapshot` is permanent, so surfaces that read
/// it are stable across views.
@MainActor
enum TrainingLoadRegistry {
    /// A training-load reading with its source identified. Every reader
    /// gets the full tuple, provenance included.
    struct TrainingLoad {
        let atl: Double
        let ctl: Double
        let tsb: Double
        let acwr: Double?
        /// TRIMP applied to today's load. Nil when nothing was recorded
        /// today.
        let todayTrimp: Double?
        let provenance: Provenance
        /// Foster (1998) monotony and strain of the last seven days, from the
        /// same daily TRIMP as ATL/CTL. Nil when the source carries no daily
        /// load or there are not seven days of it.
        var monotony: Double?
        var strain: Double?
        /// The reading this load was read for, when that is the night the
        /// Dashboard headlines. Set only by `live(from:reading:)`.
        var currentReadingID: UUID?
        /// Training since that reading has pulled readiness down: the
        /// Dashboard's "let it absorb". The advice gate holds the push on it.
        var trainedSinceReading = false

        /// Whether advice about `session` goes by this live load rather than
        /// the one frozen with it: the Dashboard's night, which is
        /// yesterday's from midnight until the next reading, and any session
        /// from today.
        func applies(to session: HRVSession) -> Bool {
            currentReadingID == session.id || Calendar.current.isDateInToday(session.endDate ?? session.startDate)
        }

        /// Display string for the as-of timestamp, in the app locale:
        /// a time today, weekday + time within a week, else date + time.
        var asOfDisplay: String {
            let formatter = DateFormatter()
            formatter.locale = LanguageManager.appLocale
            let cal = Calendar.current
            let asOf = provenance.asOf
            if cal.isDateInToday(asOf) {
                formatter.timeStyle = .short
            } else if let daysAgo = cal.dateComponents([.day], from: asOf, to: Date()).day, daysAgo < 7 {
                formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
            } else {
                formatter.setLocalizedDateFormatFromTemplate("MMMdjmm")
            }
            return formatter.string(from: asOf)
        }

        /// One-line disclosure for human display. Caller decides
        /// prominence (banner in a report, footnote in a tooltip).
        var disclosure: String {
            let time = asOfDisplay
            return String(localized: "Live · updated \(time)", bundle: LanguageManager.appBundle)
        }
    }

    /// Identifies where a `TrainingLoad` value came from and when.
    enum Provenance {
        /// In-memory cache; reflects every archive write since the
        /// cache last refreshed. `asOf` is the cache's last-refresh
        /// timestamp. Use for any "right now" surface.
        case live(asOf: Date)

        var asOf: Date {
            switch self {
            case .live(let asOf): asOf
            }
        }
    }

    // MARK: - Accessors

    /// **Live current value.** Use for dashboards, the AI's live-state
    /// block, the AI's `training.load.*` resolvers, and the live load
    /// chip. Returns nil only when the cache is genuinely cold (first
    /// launch before any refresh has completed).
    ///
    /// **Source priority matters.** Preferring
    /// `cache.sampleOn(today)` (daily-series EWMA) with a fall back to
    /// `cache.snapshot()` (cache.current) causes the AI to
    /// quote different numbers than the Dashboard.
    ///
    /// Reason: `TrainingMetricsCache.refresh()` publishes
    /// `cache.current` immediately after the 120-day dashboard
    /// calculation finishes, then kicks the 400-day Banister daily-
    /// series replay as a detached task (see TrainingMetricsCache.swift
    /// :184). Until the detached task finishes, `sampleOn(today)`
    /// returns the OLD value while `cache.current` is fresh. The
    /// Dashboard observes `cache.current` directly, so it
    /// reflects the fresh value while a registry reading the daily series
    /// would return the stale value — same physical concept, different
    /// numbers in the same minute.
    ///
    /// Order: `cache.snapshot()` (== `cache.current`) FIRST —
    /// guarantees the registry returns exactly what the Dashboard
    /// shows. Fall back to `sampleOn(today)` only when `current` is
    /// missing entirely (truly cold cache).
    ///
    /// `asOf` is when the value was computed (`computedAt`), which an
    /// invalidation does not clear, so a value computed earlier is never
    /// stamped as just updated. Nil without one.
    static func live(from cache: TrainingMetricsCache) -> TrainingLoad? {
        // `snapshot()` first: it schedules the refresh a cold or stale cache needs.
        let snapshot = cache.snapshot()
        guard let computedAt = cache.computedAt else { return nil }
        if let metrics = snapshot {
            let foster = RecoveryScoreCalculator.fosterMonotonyStrain(dailyTrimp: metrics.dailyTrimp)
            return TrainingLoad(
                atl: metrics.atl,
                ctl: metrics.ctl,
                tsb: metrics.tsb,
                acwr: metrics.acuteChronicRatio,
                todayTrimp: metrics.todayTrimp > 0 ? metrics.todayTrimp : nil,
                provenance: .live(asOf: computedAt),
                monotony: foster?.monotony,
                strain: foster?.strain
            )
        }
        return dailySeriesFallback(cache: cache, computedAt: computedAt)
    }

    /// Today's daily-series bucket, for the cold-cache window where
    /// `dailySeries[today]` is populated before `cache.current` is set. Only
    /// today's: an older day's ATL/CTL are not decayed to today and would
    /// read as live. Monotony and strain come from the series' daily TRIMP.
    private static func dailySeriesFallback(cache: TrainingMetricsCache, computedAt: Date) -> TrainingLoad? {
        guard let day = cache.sampleOn(date: Date()) else { return nil }
        let foster = RecoveryScoreCalculator.fosterMonotonyStrain(dailyTrimp: cache.dailySeries.mapValues { $0.trimp })
        return TrainingLoad(
            atl: day.atl,
            ctl: day.ctl,
            tsb: day.tsb,
            acwr: day.ctl > 0 ? day.atl / day.ctl : nil,
            todayTrimp: day.trimp,
            provenance: .live(asOf: computedAt),
            monotony: foster?.monotony,
            strain: foster?.strain
        )
    }

    /// Like `live()` but first awaits a cache refresh, so the value
    /// reflects every archive write since the last refresh.
    ///
    /// **Report generators must use this, not `live()`.** Reports
    /// capture the value once and never re-read it. `live()` reads the
    /// non-blocking `cache.snapshot()`, which returns the *previous*
    /// `current` whenever the cache was invalidated but not yet
    /// recomputed — and `invalidate()` (fired on every archive write,
    /// e.g. a workout save) clears freshness without touching `current`.
    /// So a report rendered in the window between a workout save and the
    /// background refresh landing would freeze the pre-workout TSB/ACWR.
    /// The dashboard self-heals because it observes `cache.current`
    /// and re-renders when the async refresh publishes; a one-shot report
    /// capture does not. `refresh()` fast-exits when the cache is already
    /// fresh, so this is cheap on the warm (no-workout-since) path.
    static func liveRefreshed(from cache: TrainingMetricsCache) async -> TrainingLoad? {
        await cache.refresh()
        return live(from: cache)
    }

    /// `live(from:)` read for advice about `reading`. When that is the night
    /// the Dashboard headlines, or a later reading from the same day, the load
    /// also says whether training since that night pulled readiness down.
    static func live(from cache: TrainingMetricsCache, reading: HRVSession?) -> TrainingLoad? {
        guard var load = live(from: cache) else { return nil }
        guard let reading, let headline = cache.headlineReadingID else { return load }
        if headline == reading.id {
            load.mark(reading, metrics: cache.current)
        } else if reading.sessionType != .overnight, load.applies(to: reading), let night = cache.headlineReading {
            load.mark(night, metrics: cache.current)
        }
        return load
    }

    /// `liveRefreshed(from:)` read for advice about `reading`, as
    /// `live(from:reading:)`.
    static func liveRefreshed(from cache: TrainingMetricsCache, reading: HRVSession?) async -> TrainingLoad? {
        await cache.refresh()
        return live(from: cache, reading: reading)
    }
}

extension TrainingLoadRegistry.TrainingLoad {
    /// Marks this load as read for `reading`, the night the Dashboard
    /// headlines. A night older than yesterday's is left unmarked: its report
    /// is about that morning, not about the training since.
    mutating func mark(_ reading: HRVSession, metrics: TrainingMetrics?, now: Date = Date()) {
        let calendar = Calendar.current
        let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: reading.endDate ?? reading.startDate), to: calendar.startOfDay(for: now)).day ?? .max
        guard age <= 1 else { return }
        currentReadingID = reading.id
        trainedSinceReading = LiveReadiness.forReading(reading, metrics: metrics, now: now)?.pulledDownByTodaysTraining ?? false
    }
}
