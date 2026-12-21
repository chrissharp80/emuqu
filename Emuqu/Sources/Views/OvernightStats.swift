import SwiftUI

// The model of the overnight summary the charts show.

// MARK: - Overnight Stats Model

struct OvernightStats {
    /// A heart-rate point of the night: where it sits on the beats' axis and
    /// its clock time.
    struct HRPoint {
        let hr: Double
        let index: Int
        let timeMs: Int64
        let timeFormatted: String
    }

    /// The night's peak rolling RMSSD inside the search band.
    struct PeakHRV {
        let rmssd: Double
        let index: Int
        let timeMs: Int64
        let timeFormatted: String
    }

    /// The lowest sleeping heart rate; nil when no beat yielded a heart rate.
    let nadir: HRPoint?
    /// The highest sleeping heart rate; nil when no beat yielded a heart rate.
    let maxHR: Double?
    let avgHR: Double
    /// Nil when no rolling RMSSD fell inside the search band.
    let peak: PeakHRV?
    let avgRMSSD: Double
    let rollingRMSSD: [(index: Int, rmssd: Double)]
    let hrValues: [(index: Int, hr: Double)]
    /// Full recording HR/HRV data for chart plotting (no sleep boundary filter)
    let allHrValues: [(index: Int, hr: Double)]
    let allRollingRMSSD: [(index: Int, rmssd: Double)]
    let windowStartIndex: Int
    let windowEndIndex: Int
    let windowStartMs: Int64 // Timestamp in ms from session start for window start
    let windowEndMs: Int64 // Timestamp in ms from session start for window end
    let windowStartTimeFormatted: String // Clock time when analysis window starts
    let windowEndTimeFormatted: String // Clock time when analysis window ends

    // Sleep metrics: from HealthKit when available, otherwise only a rough
    // duration estimated from the recording length.
    let estimatedSleepDurationMinutes: Int
    let estimatedSleepDurationFormatted: String
    let deepSleepMinutes: Int? // HealthKit deep-stage minutes; nil when unknown
    let awakeningsCount: Int? // HealthKit awake periods inside the sleep span; nil when unknown
    let sleepEfficiency: Double? // Percent; nil when the night's wake was not measured
    let isHealthKitData: Bool // True if sleep data came from Apple Health

    /// Sleep segment boundaries for chart shading (ms from session start).
    /// Multiple entries for split nights; single entry for normal nights; empty when unknown.
    /// Values may be negative when HealthKit sleep extends before the recording start.
    let sleepSegmentRanges: [(startMs: Int64, endMs: Int64)]

    /// Chart viewport start in ms from session start.
    /// Extended beyond recording bounds when HealthKit HR data is available for uncovered segments.
    var chartStartMs: Int64
    /// Chart viewport end in ms from session start.
    var chartEndMs: Int64

    /// Apple Watch HR samples for sleep segments not covered by Polar data.
    /// Plotted as a lighter overlay so users can see HR across the full night.
    var healthKitHR: [(timeMs: Int64, hr: Double)]

    /// Organized-recovery zones (ms from session start). Rendered as faint
    /// green bands on the HRV chart so users can see where parasympathetic
    /// recovery was detected without trial-and-error window selection.
    var organizedRecoveryZones: [HRVAnalysisResult.TimeRange]

    /// The 30–70% band of the sleep window the peak-HRV search used, on the
    /// `t_ms` axis, for the chart's 30%/70% markers. Nil when the night has
    /// no known sleep boundaries (no markers then).
    var peakSearchBandMs: (earlyMs: Int64, lateMs: Int64)?

    /// The mean HR over the asleep stretches only (`AsleepHeartRate`); nil
    /// when the night has no known sleep or too few asleep beats.
    var asleepMeanHR: Double?

    /// The lowest sleeping heart rate, the bottom of the night's range.
    var minHR: Double? { nadir?.hr }

    /// Return a copy with HealthKit HR data and updated chart bounds.
    ///
    /// Updates the summary fields too, not just the chart payload: when the
    /// strap recorded RR only and no usable HR came out of it, the nadir, max
    /// and mean come from the HK samples, so the summary and the chart beside
    /// it describe the same night. `sessionStart` is the date the samples'
    /// `timeMs` offsets count from.
    func withHealthKitHR(
        _ hr: [(timeMs: Int64, hr: Double)], sessionStart: Date, chartStartMs: Int64, chartEndMs: Int64
    ) -> OvernightStats {
        let s = resolvedHRSummary(from: hr, sessionStart: sessionStart)
        return OvernightStats(
            nadir: s.nadir, maxHR: s.max, avgHR: s.avg, peak: peak, avgRMSSD: avgRMSSD,
            rollingRMSSD: rollingRMSSD, hrValues: hrValues, allHrValues: allHrValues,
            allRollingRMSSD: allRollingRMSSD, windowStartIndex: windowStartIndex,
            windowEndIndex: windowEndIndex, windowStartMs: windowStartMs, windowEndMs: windowEndMs,
            windowStartTimeFormatted: windowStartTimeFormatted, windowEndTimeFormatted: windowEndTimeFormatted,
            estimatedSleepDurationMinutes: estimatedSleepDurationMinutes,
            estimatedSleepDurationFormatted: estimatedSleepDurationFormatted,
            deepSleepMinutes: deepSleepMinutes, awakeningsCount: awakeningsCount,
            sleepEfficiency: sleepEfficiency, isHealthKitData: isHealthKitData,
            sleepSegmentRanges: sleepSegmentRanges, chartStartMs: chartStartMs, chartEndMs: chartEndMs,
            healthKitHR: hr, organizedRecoveryZones: organizedRecoveryZones, peakSearchBandMs: peakSearchBandMs,
            asleepMeanHR: asleepMeanHR
        )
    }

    /// The HR summary fields, filled from HK samples when the RR-derived path
    /// produced none (no nadir or no max). `OvernightStats` uses let-bound
    /// fields, so the caller builds a fresh instance from the result.
    private func resolvedHRSummary(from hr: [(timeMs: Int64, hr: Double)], sessionStart: Date) -> HRSummary {
        let own = HRSummary(nadir: nadir, max: maxHR, avg: avgHR)
        guard nadir == nil || maxHR == nil, let lowest = hr.min(by: { $0.hr < $1.hr }) else { return own }
        let sorted = hr.map(\.hr).sorted()
        let when = sessionStart.addingTimeInterval(TimeInterval(lowest.timeMs) / 1000)
        let nadirPoint = HRPoint(
            hr: lowest.hr, index: nadir?.index ?? 0, timeMs: lowest.timeMs,
            timeFormatted: OvernightChartFormatters.clockTimeFormatter.string(from: when)
        )
        return HRSummary(nadir: nadirPoint, max: sorted.last, avg: Self.trimmedMean(sorted))
    }

    struct HRSummary {
        let nadir: HRPoint?
        let max: Double?
        let avg: Double
    }

    /// 5–95 % trimmed mean once there are enough samples for trimming to mean
    /// anything; a plain mean below that.
    private static func trimmedMean(_ sorted: [Double]) -> Double {
        guard sorted.count >= 10 else {
            return sorted.reduce(0, +) / Double(max(sorted.count, 1))
        }
        let lo = Int(Double(sorted.count) * 0.05)
        let hi = Int(Double(sorted.count) * 0.95)
        let trimmed = Array(sorted[lo ..< hi])
        return trimmed.reduce(0, +) / Double(trimmed.count)
    }

    static let empty = OvernightStats(
        nadir: nil, maxHR: nil, avgHR: 0, peak: nil,
        avgRMSSD: 0, rollingRMSSD: [], hrValues: [],
        allHrValues: [], allRollingRMSSD: [],
        windowStartIndex: 0, windowEndIndex: 0,
        windowStartMs: 0, windowEndMs: 0,
        windowStartTimeFormatted: "", windowEndTimeFormatted: "",
        estimatedSleepDurationMinutes: 0, estimatedSleepDurationFormatted: "",
        deepSleepMinutes: 0, awakeningsCount: 0, sleepEfficiency: nil,
        isHealthKitData: false,
        sleepSegmentRanges: [],
        chartStartMs: 0, chartEndMs: 0,
        healthKitHR: [],
        organizedRecoveryZones: []
    )
}

extension OvernightStats {
    /// A stat card's number, or "—" when the night has none.
    static func wholeNumberOrDash(_ value: Double?) -> String {
        value.map { String(format: "%.0f", locale: LanguageManager.appLocale, $0) } ?? "—"
    }
}
