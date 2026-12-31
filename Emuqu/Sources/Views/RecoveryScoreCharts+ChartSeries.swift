// The two charts' point series, built off the render path: rolling 5-minute
// RMSSD and 15-second HR, each skipping artifact-flagged beats.

import Charts
import SwiftUI

extension RecoveryScoreCharts {
    struct RMSSDPoint: Identifiable {
        let id = UUID()
        let time: Date
        let rmssd: Double
    }

    /// Compute a rolling RMSSD trace from the session's RR series.
    /// 5-minute windows, stepped every minute. Skips successive-difference
    /// pairs where either beat is flagged as an artifact so movement spikes
    /// and ectopic beats don't inflate the line out of proportion with the
    /// analyzer's headline RMSSD (which already excludes those beats).
    /// Empty when `rrSeries` is nil.
    ///
    /// Two design points:
    ///   1. Off the render path: called only from
    ///      `rebuildChartSeries()` (the `.task(id: session.id)` load
    ///      pass); the chart body reads `rmssdChartSeries` @State.
    ///      Static + explicit inputs so the walk runs on a detached
    ///      task without capturing the view.
    ///   2. The per-window index collection does not re-scan `points`
    ///      from index 0 for every 1-minute window step —
    ///      O(windows × beats), quadratic over a full night. It is
    ///      a single forward two-pointer pass: `t_ms` is cumulative
    ///      beat time (monotonically non-decreasing), so each window's
    ///      contents are the contiguous run points[lo..<hi] and both
    ///      bounds only ever advance. Same windows, same flag-gated
    ///      successive-difference pairs, same RMSSD per window.
    ///
    /// `lo` is the first index with t_ms >= startMs and `hi` the first with
    /// t_ms >= windowEnd, so the window's beats are points[lo..<hi] and
    /// artifactFlags is consulted by the same indices (it is a parallel array
    /// to series.points).
    nonisolated static func buildRMSSDSeries(
        series: RRSeries?,
        flags: [ArtifactFlags]?
    ) -> [RMSSDPoint] {
        guard let series, !series.points.isEmpty,
              let firstT = series.points.first?.t_ms, let lastT = series.points.last?.t_ms
        else { return [] }
        let points = series.points
        let windowMs: Int64 = 5 * 60 * 1000
        var out: [RMSSDPoint] = []
        var startMs = firstT
        var lo = 0
        var hi = 0
        while startMs <= lastT - windowMs {
            while lo < points.count, points[lo].t_ms < startMs { lo += 1 }
            if hi < lo { hi = lo }
            while hi < points.count, points[hi].t_ms < startMs + windowMs { hi += 1 }
            if let rmssd = windowRMSSD(points: points, flags: flags, lo: lo, hi: hi) {
                out.append(RMSSDPoint(time: series.clockTime(forTMs: startMs), rmssd: rmssd))
            }
            startMs += 60 * 1000
        }
        return out
    }

    /// Shared estimator; see `TimeDomainAnalyzer.rmssd(points:range:isValid:)`.
    /// A beat counts when it is not flagged artifact and its interval is in
    /// the physiological range, the same per-beat gate as
    /// `TimeDomainAnalyzer.peakScanRMSSD` (the overnight-charts trace). A
    /// pair split by a recording break is not a successive difference and is
    /// skipped.
    ///
    /// Nil unless the window holds at least 30 beats and 20 clean successive
    /// pairs — below that the estimate is noise, not a data point. (The peak
    /// scan's own floor differs: 30 clean beats and a result under 300 ms.)
    nonisolated private static func windowRMSSD(points: [RRPoint], flags: [ArtifactFlags]?, lo: Int, hi: Int) -> Double? {
        guard hi - lo >= 30 else { return nil }
        let isValid: (Int) -> Bool = { offset in
            let absolute = lo + offset
            let isArtifact = flags.map { absolute < $0.count && $0[absolute].isArtifact } ?? false
            return !isArtifact && HRVConstants.RRInterval.isValid(points[absolute].rr_ms)
        }
        let breaks = TimeDomainAnalyzer.beatsNotAdjacentToPrevious(in: points, range: lo ..< hi)
        let validPairs = (1 ..< hi - lo).count { isValid($0) && isValid($0 - 1) && !breaks.contains(lo + $0) }
        guard validPairs >= 20 else { return nil }
        return TimeDomainAnalyzer.rmssd(points: points, range: lo ..< hi, isValid: isValid)
    }

    struct HRPoint: Identifiable {
        let id = UUID()
        let time: Date
        let hr: Double
    }

    /// HR sampled every 15s from the strap's beat stream. When the
    /// strap RR series isn't available (older sessions whose raw beat
    /// stream was pruned post-acceptance), fall back to HealthKit HR
    /// samples covering the same sleep window.
    ///
    /// Off the render path alongside
    /// `buildRMSSDSeries` (called from `rebuildChartSeries()` only;
    /// the chart body reads `hrChartSeries` @State). A single
    /// forward pass.
    nonisolated static func buildHRSeries(
        series: RRSeries?,
        flags: [ArtifactFlags]?,
        fallbackHRSamples: [(date: Date, hr: Double)]
    ) -> [HRPoint] {
        guard let series, !series.points.isEmpty else {
            // Fallback path — HealthKit HR samples for the sleep window.
            return fallbackHRSamples.map { HRPoint(time: $0.date, hr: $0.hr) }
        }
        let stepMs: Int64 = 15 * 1000
        var out: [HRPoint] = []
        var nextEmitMs: Int64 = series.points.first?.t_ms ?? 0
        for (idx, p) in series.points.enumerated() {
            guard let hr = strapHR(p, idx: idx, flags: flags), p.t_ms >= nextEmitMs else { continue }
            out.append(HRPoint(time: series.clockTime(forTMs: p.t_ms), hr: hr))
            nextEmitMs = p.t_ms + stepMs
        }
        return out
    }

    /// Prefer the device-reported HR when present; otherwise derive from the RR
    /// interval (60_000 / rr_ms).
    ///
    /// Apply the same artifact gate the HRV chart uses
    /// (`buildRMSSDSeries`). Without this, a single bad RR interval (~320 ms
    /// ectopic / dropout) computes to 187 bpm and surfaces as a tall spike on
    /// the overnight HR chart, far above a nocturnal HR of 50–60. Skipping
    /// artifact-flagged beats matches what the HRV chart does and drops the
    /// bogus spikes.
    nonisolated private static func strapHR(_ p: RRPoint, idx: Int, flags: [ArtifactFlags]?) -> Double? {
        if let flags, idx < flags.count, flags[idx].isArtifact { return nil }
        if let devHR = p.hr { return Double(devHR) }
        guard p.rr_ms > 0 else { return nil }
        return 60_000.0 / Double(p.rr_ms)
    }
}
