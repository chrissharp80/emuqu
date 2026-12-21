// The heart-rate chart card with its zone bands, and the x-axis domain
// every time-series chart shares.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension WorkoutStatsCards {
    // The time-series charts all reach into `WorkoutMetadata.samples` — the
    // per-second snapshot array persisted on finalize by WorkoutRecorder.

    /// Shared X-axis upper bound. Charts' auto-scaled axis ends on
    /// whatever tick it decides on (often 75 min on a 63 min walk, leaving
    /// dead space on the right), so we clamp to the real session duration
    /// plus a small cushion and the series always fills the plotting area.
    func chartXDomain(samples: [WorkoutSample]) -> ClosedRange<Double> {
        let maxMin = Double(samples.last?.offsetSec ?? 0) / 60.0
        return 0 ... max(1.0, maxMin)
    }

    /// Heart-rate over time with Z1–Z5 background colour bands. The bands
    /// are computed from the user's effective max HR (50-60-70-80-90 %),
    /// giving a persistent visual reference that makes "where was I?"
    /// obvious at a glance without squinting at Y-axis ticks.
    func hrChartCard(samples: [WorkoutSample]) -> some View {
        let points: [(Double, Int)] = samples.compactMap { s in
            guard let hr = s.heartRate else { return nil }
            return (Double(s.offsetSec) / 60.0, hr)
        }
        let userMax = settingsManager.settings.effectiveMaxHR
        return chartShell(title: String(localized: "Heart Rate", bundle: LanguageManager.appBundle)) {
            if points.count >= 2 {
                hrChart(points: points, samples: samples, userMax: userMax)
            } else {
                emptyChartText(String(localized: "No HR samples captured.", bundle: LanguageManager.appBundle))
            }
        }
    }

    /// One line per run of heart rate (`SeriesRuns`): a strap dropout's
    /// hole is left open rather than bridged.
    private func hrChart(points: [(Double, Int)], samples: [WorkoutSample], userMax: Int) -> some View {
        let runs = SeriesRuns.runs(of: points.map(\.0), maxGap: SeriesRuns.workoutMaxGapMinutes)
        return Chart {
            hrZoneBands(points: points, userMax: userMax)
            ForEach(Array(points.enumerated()), id: \.offset) { index, pt in
                LineMark(
                    x: .value("Minutes", pt.0),
                    y: .value("HR", pt.1),
                    series: .value("Run", runs[index])
                )
                .foregroundStyle(AppTheme.fitnessAccent)
                .interpolationMethod(.monotone)
            }
        }
        .chartYAxis { Self.leadingGridAxis }
        .chartYScale(domain: hrChartDomain(points: points.map(\.1), userMax: userMax))
        .chartXScale(domain: chartXDomain(samples: samples))
        .frame(height: 150)
        .summaryChartAccessibility(String(localized: "Heart Rate", bundle: LanguageManager.appBundle))
    }

    /// Zone backgrounds, clamped to the Y domain so a walk that never touched
    /// Z5 still lays its Z5 band down where it WOULD be, for spatial
    /// consistency across sessions.
    private func hrZoneBands(points: [(Double, Int)], userMax: Int) -> some ChartContent {
        ForEach(Array(Self.hrZones(userMax: userMax).enumerated()), id: \.offset) { _, z in
            RectangleMark(
                xStart: .value("t0", points.first?.0 ?? 0),
                xEnd: .value("t1", points.last?.0 ?? 0),
                yStart: .value("lo", z.lo),
                yEnd: .value("hi", z.hi)
            )
            .foregroundStyle(z.color)
        }
    }

    /// Each band starts at the first whole bpm the zone classifier
    /// (`HRZone.classify`, by fraction of max HR) puts in that zone, the
    /// fraction of max rounded up (less a float tolerance, so 0.6 x 150 is
    /// 90, not 91), so a heart rate drawn inside a band is in that zone.
    private static func hrZones(userMax: Int) -> [(lo: Int, hi: Int, color: Color)] {
        let edge = { (fraction: Double) in Int((Double(userMax) * fraction - 1e-9).rounded(.up)) }
        return [
            (edge(0.50), edge(0.60), Color(red: 0.40, green: 0.80, blue: 0.55).opacity(0.10)),
            (edge(0.60), edge(0.70), Color(red: 0.55, green: 0.85, blue: 0.45).opacity(0.12)),
            (edge(0.70), edge(0.80), Color(red: 0.95, green: 0.80, blue: 0.30).opacity(0.14)),
            (edge(0.80), edge(0.90), Color(red: 0.95, green: 0.55, blue: 0.25).opacity(0.16)),
            (edge(0.90), userMax + 10, Color(red: 0.90, green: 0.35, blue: 0.35).opacity(0.18))
        ]
    }

    /// Keep the HR chart domain tight around the actual data instead of
    /// stretching to 0–userMax, otherwise a 130-bpm walk plots in the bottom
    /// 15% of the card with all the detail invisible. The top follows the
    /// highest sample, not the user's max HR: that max may be an age-formula
    /// estimate below what the heart really reached, and a capped axis drew
    /// the top of the line off the chart.
    func hrChartDomain(points: [Int], userMax: Int) -> ClosedRange<Int> {
        guard let minHR = points.min(), let maxHR = points.max() else {
            return 40 ... max(userMax, 160)
        }
        let lower = max(40, minHR - 10)
        return lower ... max(lower + 10, maxHR + 10)
    }
}
