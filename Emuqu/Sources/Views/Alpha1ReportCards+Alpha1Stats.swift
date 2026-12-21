// The alpha-1 session statistics the card and route map show, computed once per session
// and sample set and kept in the stats cache, and the MIN provenance log.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension Alpha1ReportCards {
    /// Everything we need to summarise an α1 session in one struct.
    struct Alpha1Stats {
        let avgAlpha1: Double?
        let maxAlpha1: Double?
        let minAlpha1: Double?
        let secondsBelowAT1: Int     // α1 ≥ 0.75 (EASY — below aerobic threshold)
        let secondsBetween: Int      // 0.50 ≤ α1 < 0.75 (THRESHOLD — LT1-LT2 band)
        let secondsAboveAT2: Int     // α1 < 0.50 (HARD — above anaerobic threshold)
        let firstAT1Crossing: (offsetSec: Int, hr: Int?)?
        var totalSec: Int { secondsBelowAT1 + secondsBetween + secondsAboveAT2 }
        var distributionLabel: String {
            guard totalSec > 0 else { return "" }
            let easy = LocalizedDuration.minutes(secondsBelowAT1 / 60)
            let threshold = LocalizedDuration.minutes(secondsBetween / 60)
            let hard = LocalizedDuration.minutes(secondsAboveAT2 / 60)
            return String(
                localized: "Easy (α1 ≥ 0.75): \(easy) · Threshold (0.50–0.75): \(threshold) · Above AT2: \(hard)",
                bundle: LanguageManager.appBundle
            )
        }
    }

    /// Walk the sample series once to extract all α1 statistics the hero
    /// card and report need.
    ///
    /// First-AT1-crossing detector: 120 s warmup window, α1 at or above 0.75
    /// after it, then 180 s sustained below — the rule the snapshot builder
    /// (through `alpha1BandTotals`) and the PDF also use, with the same
    /// `maxSampleGapSec` timing and ectopic-shadow exclusion. The sustain MUST be
    /// longer than α1's 120 s rolling window — that's what keeps an
    /// ectopic-induced dip (which contaminates the window for exactly
    /// one window-length) from ever satisfying the sustain check. 180 s
    /// also matches the ≥ 3-min ramp-phase length Rogers & Gronwald's
    /// validation protocol uses to identify LT1. A 30 s sustain lets
    /// single-ectopic shadows through.
    ///
    /// Memoized. SwiftUI body re-renders run this from
    /// `alpha1ReportCard` 50+ times per second on the post-summary screen —
    /// same input, same output every time. Without a cache the export log
    /// fills with duplicate `[α1Stats]` lines and the screen stutters when
    /// other views compose alongside.
    func alpha1Stats(samples: [WorkoutSample]) -> Alpha1Stats {
        let cacheKey = alpha1CacheKey(sessionId: session.id, samples: samples)
        if let cached = statsCache.lookup(key: cacheKey) {
            return cached
        }
        let shadows = Self.ectopicShadows(in: samples)
        let bands = Self.alpha1BandTotals(samples: samples, shadows: shadows)
        let cleanValues = collectCleanAlpha1Values(samples: samples, shadows: shadows)
        let cleanStats = cleanMinMaxAvg(values: cleanValues)
        logAlpha1MinProvenance(min: cleanStats.min, samples: samples, shadows: shadows, cleanCount: cleanValues.count)
        let result = Alpha1Stats(
            avgAlpha1: cleanStats.avg,
            maxAlpha1: cleanStats.max,
            minAlpha1: cleanStats.min,
            secondsBelowAT1: bands.belowAT1,
            secondsBetween: bands.between,
            secondsAboveAT2: bands.aboveAT2,
            firstAT1Crossing: bands.firstCrossing
        )
        statsCache.store(key: cacheKey, value: result)
        return result
    }
}

private func alpha1CacheKey(sessionId: UUID, samples: [WorkoutSample]) -> Alpha1StatsCache.Key {
    var values = Hasher()
    for alpha1 in samples.lazy.compactMap(\.alpha1) { values.combine(alpha1) }
    return Alpha1StatsCache.Key(
        sessionId: sessionId,
        count: samples.count,
        firstAlphaOffset: samples.first(where: { $0.alpha1 != nil })?.offsetSec,
        lastAlphaOffset: samples.last(where: { $0.alpha1 != nil })?.offsetSec,
        alphaSampleCount: samples.lazy.compactMap { $0.alpha1 }.count,
        alphaValuesHash: values.finalize()
    )
}

/// Log MIN's provenance so we can verify the outlier rejection is actually
/// working on a real device without guessing. If the logged offset lands
/// inside a shadow range or near an ectopic dip, the filter's doing its job;
/// if it lands somewhere the chart looks clean, that's the next thing to
/// investigate.
///
/// Gated to DEBUG. The compute is memoized so this only
/// fires once per unique input, but DEBUG-only is the right baseline for
/// "MIN provenance" diagnostics — release builds shouldn't be exporting
/// per-render compute logs.
private func logAlpha1MinProvenance(min minVal: Double?, samples: [WorkoutSample], shadows: [Alpha1ReportCards.EctopicShadow], cleanCount: Int) {
    #if DEBUG
        guard let minVal else { return }
        let minSample = samples.first { ($0.alpha1 ?? .infinity) == minVal }
        let offset = minSample?.offsetSec ?? -1
        let shadowsDesc = shadows.map { "[\($0.startSec)-\($0.endSec)]" }.joined(separator: ",")
        debugLog("[α1Stats] MIN=\(String(format: "%.3f", minVal)) @ offset=\(offset)s · shadows=\(shadowsDesc) · clean-sample-count=\(cleanCount)/\(samples.compactMap(\.alpha1).count)")
    #endif
}

/// Collect α1 values that aren't inside an ectopic-shadow range: the input
/// to the MIN / MAX / AVG row.
private func collectCleanAlpha1Values(
    samples: [WorkoutSample],
    shadows: [Alpha1ReportCards.EctopicShadow]
) -> [Double] {
    Alpha1ReportCards.timedCleanAlpha1(samples: samples, shadows: shadows).map { $0.alpha1 }
}

/// MIN/MAX/AVG of the shadow-cleaned values. No further outlier pass: the
/// artifact dips are already gone (`ectopicShadows(in:)`), and a two-sided
/// median-distance filter discards real hard efforts — in an interval
/// session with most of the time easy, every interval sample sits "far" from
/// the median and MIN would read about 0.85 while the band line reports
/// minutes above AT2.
private func cleanMinMaxAvg(values: [Double]) -> (min: Double?, max: Double?, avg: Double?) {
    guard !values.isEmpty else { return (nil, nil, nil) }
    return (values.min(), values.max(), values.reduce(0, +) / Double(values.count))
}
