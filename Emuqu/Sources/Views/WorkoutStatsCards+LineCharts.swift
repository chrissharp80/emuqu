// The pace, power and cadence chart cards, the sport-aware filters that
// clean their series, and the chart shell they share.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension WorkoutStatsCards {
    /// Sport-appropriate speed ceiling in km/h — anything above this is
    /// implausible and almost certainly a sensor outlier. The pace chart drops
    /// samples over it, so a fast ride keeps its descents while a walk loses
    /// a GPS teleport.
    private var sportSpeedCeiling: Double {
        switch session.sport {
        case .walk, .hike, .treadmill: return 14.0    // ~8.7 mph
        case .run, .trailRun: return 28.0             // ~17 mph (elite sprint)
        case .bike, .indoorBike: return 80.0          // ~50 mph descent
        case .none: return 50.0
        default: return 50.0
        }
    }

    /// Pace over time (min/km OR min/mi depending on user Units preference).
    /// The Y axis is not inverted (see `paceDomain`): faster pace plots lower.
    func paceChartCard(samples: [WorkoutSample]) -> some View {
        let points = paceChartPoints(samples: samples)
        return chartShell(title: String(localized: "Pace (\(units.paceSuffix))", bundle: LanguageManager.appBundle)) {
            paceChartBody(points: points, samples: samples, label: String(localized: "Pace (\(units.paceSuffix))", bundle: LanguageManager.appBundle))
        }
    }

    @ViewBuilder
    private func paceChartBody(points: [(Double, Double)], samples: [WorkoutSample], label: String) -> some View {
        if points.count >= 2 {
            simpleLineChart(points: points, tint: AppTheme.primary, samples: samples, height: 140, label: label)
                .chartYScale(domain: paceDomain(points: points.map(\.1)))
                .chartYAxis { Self.leadingGridAxis }
        } else {
            emptyChartText(String(localized: "Not enough movement for a pace chart.", bundle: LanguageManager.appBundle))
        }
    }

    /// Leading axis with a grid line and the default label on every mark.
    /// The one Y axis of the HR, pace and elevation charts.
    static var leadingGridAxis: some AxisContent {
        AxisMarks(position: .leading) { _ in
            AxisGridLine()
            AxisValueLabel()
        }
    }

    /// Convert to min/km (or min/mi) and drop absurd values so one GPS
    /// jitter point doesn't flatten the chart: slower than 1 km/h, or faster
    /// than the sport's `sportSpeedCeiling`.
    private func paceChartPoints(samples: [WorkoutSample]) -> [(Double, Double)] {
        let ceiling = sportSpeedCeiling
        return samples.compactMap { s in
            guard let pace = s.paceSecPerKm, pace > 0 else { return nil }
            let kmhEquivalent = 3600.0 / pace
            guard kmhEquivalent > 1.0, kmhEquivalent < ceiling else { return nil }
            return (Double(s.offsetSec) / 60.0, units.paceDisplayMinutes(from: pace))
        }
    }

    /// One monotone line over minutes-from-start, x-scaled to the session.
    /// Shared by the pace, cadence and power cards.
    func simpleLineChart(points: [(Double, Double)], tint: Color, samples: [WorkoutSample], height: CGFloat, label: String) -> some View {
        Chart(points, id: \.0) { pt in
            LineMark(
                x: .value("Minutes", pt.0),
                y: .value("Value", pt.1)
            )
            .foregroundStyle(tint)
            .interpolationMethod(.monotone)
        }
        .chartXScale(domain: chartXDomain(samples: samples))
        .frame(height: height)
        .summaryChartAccessibility(label)
    }

    /// Power (watts) over time, from whatever filled `powerWatts`: a running
    /// foot pod (Stryd etc.), a cycling power meter or a rower. Titled
    /// "Running Power" only for on-foot sports. A 0 W reading (coasting) is
    /// plotted; a row without power is not.
    func powerChartCard(samples: [WorkoutSample]) -> some View {
        let points = Self.powerChartPoints(samples)
        return chartShell(title: powerChartTitle) {
            if points.count >= 2 {
                simpleLineChart(points: points, tint: .yellow, samples: samples, height: 140, label: powerChartTitle)
                bestPowerRow(BestPowerEfforts(samples: samples))
            } else {
                emptyChartText(String(localized: "No power data.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// The workout's best 1-, 5- and 20-minute mean power, each only when
    /// the workout had enough power data to fill it.
    @ViewBuilder
    func bestPowerRow(_ best: BestPowerEfforts) -> some View {
        if let line = Self.bestPowerLine(best) {
            Text(line)
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    /// "Best power: 1 min 182 W · 5 min 151 W · 20 min 128 W", nil with none.
    static func bestPowerLine(_ best: BestPowerEfforts) -> String? {
        let b = LanguageManager.appBundle
        let parts = [
            best.oneMinute.map { String(localized: "1 min \($0) W", bundle: b) },
            best.fiveMinutes.map { String(localized: "5 min \($0) W", bundle: b) },
            best.twentyMinutes.map { String(localized: "20 min \($0) W", bundle: b) }
        ].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return String(localized: "Best power: \(parts.joined(separator: " · "))", bundle: b)
    }

    /// (minutes, watts) for each row with a power reading, 0 W included.
    static func powerChartPoints(_ samples: [WorkoutSample]) -> [(Double, Double)] {
        samples.compactMap { s in
            guard let w = s.powerWatts else { return nil }
            return (Double(s.offsetSec) / 60.0, Double(w))
        }
    }

    private var powerChartTitle: String {
        switch session.sport {
        case .run, .trailRun, .treadmill, .walk, .hike:
            return String(localized: "Running Power (W)", bundle: LanguageManager.appBundle)
        case .bike, .indoorBike, .airBike, .row, .crossFit, .none:
            return String(localized: "Power", bundle: LanguageManager.appBundle)
        }
    }

    /// Cadence over time (steps / min) — foot pod if available, else pedometer.
    /// Filtered by `filterCadence`: a sport cap, then a tail-spike check of the
    /// last 15 samples against the trailing median (≥ 1.5× is dropped), which
    /// removes the stop-time spike foot pods emit without losing real data.
    func cadenceChartCard(samples: [WorkoutSample]) -> some View {
        let raw: [(Double, Double)] = samples.compactMap { s in
            guard let cad = s.cadenceStepsPerMin, cad > 0 else { return nil }
            return (Double(s.offsetSec) / 60.0, cad)
        }
        let points = filterCadence(raw, sport: session.sport ?? .walk)
        return chartShell(title: String(localized: "Cadence (spm)", bundle: LanguageManager.appBundle)) {
            if points.count >= 2 {
                simpleLineChart(points: points, tint: .purple, samples: samples, height: 140, label: String(localized: "Cadence (spm)", bundle: LanguageManager.appBundle))
            } else {
                emptyChartText(String(localized: "No cadence data.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// Sport-aware cadence filter. Two passes:
    ///   1. Physiological cap. Walking / hiking cadence above ~125 spm
    ///      is mechanically implausible (that's jogging cadence) — foot
    ///      pods sometimes emit spurious doublings. Drop any sample
    ///      over the sport's upper bound.
    ///   2. Tail-spike rejection against the trailing 30-sample median.
    ///      Checks the last ≤ 15 samples (3 is too few — multi-sample
    ///      tail artefacts slip through), ≥ 1.5× baseline
    ///      median gets dropped.
    /// A walk whose final 5-10 samples show 140 spm is case 1: foot-pod
    /// noise at stop time that a per-row threshold alone can't catch.
    func filterCadence(_ points: [(Double, Double)], sport: Sport) -> [(Double, Double)] {
        Self.truncatingTailSpike(points.filter { $0.1 <= Self.cadenceCap(for: sport) })
    }

    /// Sport-specific plausible maxima. Walk/hike cadence tops out well below
    /// the jogging floor (~150 spm), so anything over 125 on a walk is
    /// artefact. Run / trail-run cadence reaches ~210 at a sprint; the cap is
    /// 220 to leave that margin.
    private static func cadenceCap(for sport: Sport) -> Double {
        switch sport {
        case .walk, .hike: 125
        case .run, .trailRun: 220
        case .treadmill: 220
        case .bike, .indoorBike, .airBike: 140  // RPM, not spm, but same numeric ceiling
        case .row: 60                  // strokes per minute — elite race pace tops ~50
        case .crossFit: 60             // functional reps — generic indoor ceiling, like row
        }
    }

    /// Trailing-15 region checked against the median of the preceding 30
    /// samples. If any tail sample is ≥ 1.5× the baseline median, truncate
    /// from there. Fewer than 20 samples are returned as they are; from 20 on
    /// the baseline holds at least 15 values.
    private static func truncatingTailSpike(_ capped: [(Double, Double)]) -> [(Double, Double)] {
        guard capped.count >= 20 else { return capped }
        let suspectCount = min(15, capped.count / 4)
        let baselineEnd = capped.count - suspectCount
        let baselineStart = max(0, baselineEnd - 30)
        let baselineValues = Array(capped[baselineStart ..< baselineEnd]).map(\.1).sorted()
        let mid = baselineValues.count / 2
        let baselineMedian = baselineValues.count.isMultiple(of: 2)
            ? (baselineValues[mid - 1] + baselineValues[mid]) / 2
            : baselineValues[mid]
        let spikeThreshold = baselineMedian * 1.5
        for i in baselineEnd ..< capped.count where capped[i].1 >= spikeThreshold {
            return Array(capped[0 ..< i])
        }
        return capped
    }

    @ViewBuilder
    func chartShell(title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func emptyChartText(_ msg: String) -> some View {
        Text(msg)
            .font(.caption)
            .foregroundStyle(AppTheme.textTertiary)
    }

    func paceDomain(points: [Double]) -> ClosedRange<Double> {
        guard let minP = points.min(), let maxP = points.max() else {
            return 0 ... 20
        }
        // Pad 10% on each side so line doesn't kiss the axis.
        let pad = max(0.1, (maxP - minP) * 0.1)
        // Not inverted: pace is "min per km/mi", so lower is faster and plots
        // lower. Negating values would flip it at the cost of negative tick
        // labels.
        return max(0, minP - pad) ... (maxP + pad)
    }
}
