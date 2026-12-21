// The elevation profile card and the altitude-over-distance series behind it.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

extension WorkoutStatsCards {
    /// The x-domain ends at the last plotted point's distance, so the chart
    /// never extends into dead space past the data (the stored
    /// `distanceMeters` aggregate can run past the last GPS fix).
    var elevationCard: some View {
        let imperial = units.resolved == .imperial
        let xLabel = LocalizedUnit.symbol(imperial ? UnitLength.miles : UnitLength.kilometers)
        let yLabel = LocalizedUnit.symbol(imperial ? UnitLength.feet : UnitLength.meters)
        let points = elevationPoints(imperial: imperial)
        return chartShell(title: String(localized: "Elevation (\(yLabel))", bundle: LanguageManager.appBundle)) {
            elevationChart(points, maxX: points.last?.distance ?? 0, xLabel: xLabel, yLabel: yLabel)
        }
    }

    /// Unit-aware conversion: x (distance) and y (altitude) both follow the
    /// user's preference — imperial users get miles on x and feet on y.
    private func elevationPoints(imperial: Bool) -> [FitnessSummaryCards.ElevationPoint] {
        let distanceScale = distanceScale(imperial: imperial)
        let altitudeScale = imperial ? UnitConstants.feetPerMeter : 1.0
        let starts = session.workoutMetadata?.gpsSegmentStarts(count: track.count) ?? []
        return Self.elevationSeries(track, starts: starts).map { pt in
            FitnessSummaryCards.ElevationPoint(
                distance: (pt.distance * 1_000) * distanceScale, // convert back from km then apply
                altitude: pt.altitude * altitudeScale,
                segment: pt.segment
            )
        }
    }

    @ViewBuilder
    private func elevationChart(
        _ points: [FitnessSummaryCards.ElevationPoint],
        maxX: Double,
        xLabel: String,
        yLabel: String
    ) -> some View {
        if points.count >= 2 {
            // Indexed: standing still repeats a cumulative distance, and
            // duplicate ids confuse Charts.
            Chart(Array(points.enumerated()), id: \.offset) { _, point in
                elevationMarks(point, xLabel: xLabel, yLabel: yLabel)
            }
            .chartXScale(domain: 0 ... max(0.1, maxX))
            .chartYAxis { Self.leadingGridAxis }
            .frame(height: 140)
            .summaryChartAccessibility(String(localized: "Elevation (\(yLabel))", bundle: LanguageManager.appBundle))
        } else {
            Text(String(localized: "Not enough GPS fixes for an elevation chart.", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textTertiary)
        }
    }

    /// Altitude against cumulative distance (km). Distance runs over every
    /// fix, but only fixes with a valid altitude (`verticalAccuracy` ≥ 0) are
    /// plotted: CoreLocation marks a missing altitude with a negative
    /// accuracy, and its 0 is not sea-level terrain. No distance is added
    /// across a join between recorded segments (`starts`), and each point
    /// carries its segment so no line is drawn across one.
    static func elevationSeries(_ track: [CLLocation], starts: [Int] = []) -> [FitnessSummaryCards.ElevationPoint] {
        guard track.count >= 2 else { return [] }
        let along = TrackSegments.cumulativeMeters(track, starts: starts)
        let segmentOf = TrackSegments.ranges(count: track.count, starts: starts).enumerated().flatMap { segment, range in
            range.map { _ in segment }
        }
        return track.indices.compactMap { i in
            guard track[i].verticalAccuracy >= 0 else { return nil }
            return FitnessSummaryCards.ElevationPoint(distance: along[i] / 1_000, altitude: track[i].altitude, segment: segmentOf[i])
        }
    }
}

// MARK: - File-scope helpers
//
// Kept outside the view. Each touches none of the view's members —
// including its private statics — and calls nothing inside it. `private`
// at file scope is fileprivate, so every call site in this file resolves.

/// Metres to the elevation chart's x unit: miles or kilometres.
private func distanceScale(imperial: Bool) -> Double {
    imperial ? 1.0 / UnitConstants.metersPerMile : 1.0 / 1_000.0
}

@ChartContentBuilder
@MainActor
private func elevationMarks(
    _ point: FitnessSummaryCards.ElevationPoint,
    xLabel: String,
    yLabel: String
) -> some ChartContent {
    AreaMark(
        x: .value("Distance (\(xLabel))", point.distance),
        y: .value("Elevation (\(yLabel))", point.altitude),
        series: .value("Run", point.segment)
    )
    .foregroundStyle(AppTheme.fitnessAccent.opacity(0.3))
    LineMark(
        x: .value("Distance (\(xLabel))", point.distance),
        y: .value("Elevation (\(yLabel))", point.altitude),
        series: .value("Run", point.segment)
    )
    .foregroundStyle(AppTheme.fitnessAccent)
    .interpolationMethod(.catmullRom)
}
