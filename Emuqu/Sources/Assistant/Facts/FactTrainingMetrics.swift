import Foundation

/// The training metrics as the fact layer reads them for one provider
/// (`HealthDataSharing`). The load figures Emuqu computes (ATL, CTL, TSB,
/// TRIMP and their daily series) are the cache's own; the metrics snapshot
/// comes without Apple Health's VO2max and workout lists under
/// `.withoutAppleHealth` (`HealthDataShaping.trainingMetrics`). Fact code
/// reads the cache only through this.
@MainActor
struct FactTrainingMetrics {
    let sharing: HealthDataSharing
    private let cache: TrainingMetricsCache

    init(_ cache: TrainingMetricsCache, sharing: HealthDataSharing) {
        self.cache = cache
        self.sharing = sharing
    }

    /// Today's load as the dashboard shows it (`TrainingLoadRegistry.live`).
    var liveLoad: TrainingLoadRegistry.TrainingLoad? {
        TrainingLoadRegistry.live(from: cache)
    }

    /// The last computed metrics, as this provider may see them; scheduling
    /// the refresh a cold or stale cache needs, as the cache's own read does.
    var metrics: TrainingMetrics? {
        HealthDataShaping.trainingMetrics(cache.snapshot(), sharing: sharing)
    }

    /// The metrics as they stand, without scheduling a refresh.
    var current: TrainingMetrics? {
        HealthDataShaping.trainingMetrics(cache.current, sharing: sharing)
    }

    /// The days the daily series covers.
    var dataAvailabilityRange: ClosedRange<Date>? {
        cache.dataAvailabilityRange
    }

    /// The daily ATL, CTL and TRIMP, by day.
    var dailySeries: [Date: TrainingMetricsCache.DaySample] {
        cache.dailySeries
    }

    /// The day's ATL, CTL and TRIMP, or nil outside the series.
    func day(_ date: Date) -> TrainingMetricsCache.DaySample? {
        cache.sampleOn(date: date)
    }

    /// Every day of the series from `cutoff` on.
    func days(since cutoff: Date) -> [TrainingMetricsCache.DaySample] {
        cache.samplesSince(cutoff)
    }
}
