// The route map coloured by alpha-1 band, its segments and legend.

import Charts
import CoreLocation
import MapKit
import SwiftUI

extension Alpha1ReportCards {
    /// Second map — the route colored by α1 band so the user can see
    /// WHERE on the walk they crossed thresholds. Requires both GPS track
    /// and α1 samples. Uses multiple `MapPolyline`s (one per band segment)
    /// since SwiftUI Map doesn't support gradient strokes.
    @ViewBuilder
    func alpha1RouteColoredCard(track: [CLLocation]) -> some View {
        let samples = session.workoutMetadata?.samples ?? []
        let segments = alpha1RouteSegments(track: track, samples: samples, startDate: session.startDate)
        if segments.count >= 2 {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Route by α1 band", bundle: LanguageManager.appBundle))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                alpha1RouteMap(segments: segments, coords: track.map(\.coordinate))
                    // The bands are colours on a map; VoiceOver gets the time
                    // in each band instead.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(String(localized: "Route coloured by α1 band. \(alpha1Stats(samples: samples).distributionLabel)", bundle: LanguageManager.appBundle)))
                alpha1BandLegend
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func alpha1RouteMap(segments: [Alpha1Segment], coords allCoords: [CLLocationCoordinate2D]) -> some View {
        Map(initialPosition: .region(alpha1RegionForTrack(allCoords))) {
            alpha1RouteLines(segments)
            if let start = allCoords.first {
                Marker(String(localized: "Start", bundle: LanguageManager.appBundle), coordinate: start).tint(AppTheme.sage)
            }
            if let end = allCoords.last {
                Marker(String(localized: "End", bundle: LanguageManager.appBundle), coordinate: end).tint(AppTheme.terracotta)
            }
        }
        .mapStyle(.standard(elevation: .realistic))
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// Each band over its black casing (`Alpha1RouteColors`). Every casing
    /// first, then every band, so a casing never covers the end of the band
    /// before it.
    @MapContentBuilder
    private func alpha1RouteLines(_ segments: [Alpha1Segment]) -> some MapContent {
        ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
            MapPolyline(coordinates: seg.coordinates)
                .stroke(Alpha1RouteColors.casing, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        }
        ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
            MapPolyline(coordinates: seg.coordinates)
                .stroke(seg.color, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
    }

    private var alpha1BandLegend: some View {
        HStack(spacing: 14) {
            bandLegend(color: Alpha1RouteColors.easy, label: String(localized: "Easy (≥0.75)", bundle: LanguageManager.appBundle))
            bandLegend(color: Alpha1RouteColors.threshold, label: String(localized: "Threshold", bundle: LanguageManager.appBundle))
            bandLegend(color: Alpha1RouteColors.hard, label: String(localized: "Hard (<0.50)", bundle: LanguageManager.appBundle))
        }
        .font(.caption2)
        .foregroundStyle(AppTheme.textSecondary)
    }

    /// Group consecutive track points into segments of the same α1 band.
    /// Each segment carries its coordinate list and rendering colour.
    private struct Alpha1Segment {
        let coordinates: [CLLocationCoordinate2D]
        let color: Color
    }

    private func alpha1RouteSegments(
        track: [CLLocation],
        samples: [WorkoutSample],
        startDate: Date
    ) -> [Alpha1Segment] {
        guard !track.isEmpty else { return [] }
        let readings = Self.cleanAlpha1Readings(samples)
        guard !readings.isEmpty else { return [] }
        var builder = Alpha1SegmentBuilder()
        let offsets = TrackSampleAlignment.activeOffsets(of: track, session: session)
        let starts = Set(session.workoutMetadata?.gpsSegmentStarts(count: track.count) ?? [])
        for (index, (fix, placed)) in zip(track, offsets).enumerated() {
            if starts.contains(index) { builder.breakLine() }
            let offset = placed ?? Int(fix.timestamp.timeIntervalSince(startDate).rounded())
            builder.add(fix.coordinate, color: Self.bandColor(atOffset: offset, readings: readings))
        }
        return builder.finish()
    }

    /// α1 readings sorted by offset (the last sample wins at a repeated
    /// offset), leaving out samples inside beat-artifact dips — the same
    /// exclusion the band minutes and min / max on this screen apply.
    private static func cleanAlpha1Readings(_ samples: [WorkoutSample]) -> [(offset: Int, alpha1: Double)] {
        let shadows = ectopicShadows(in: samples)
        let byOffset: [Int: Double] = samples.reduce(into: [:]) { acc, s in
            guard let a = s.alpha1, !shadows.contains(where: { $0.contains(offsetSec: s.offsetSec) }) else { return }
            acc[s.offsetSec] = a
        }
        return byOffset.sorted { $0.key < $1.key }.map { (offset: $0.key, alpha1: $0.value) }
    }

    /// Band colour from the nearest-earlier clean α1 reading to this track
    /// offset, found by binary search over the sorted readings.
    private static func bandColor(atOffset offsetSec: Int, readings: [(offset: Int, alpha1: Double)]) -> Color {
        var low = 0
        var high = readings.count
        while low < high {
            let mid = (low + high) / 2
            if readings[mid].offset <= offsetSec { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return Alpha1RouteColors.noReading }
        let a = readings[low - 1].alpha1
        if a >= HRVConstants.DFA.alpha1AerobicThreshold { return Alpha1RouteColors.easy }
        if a >= HRVConstants.DFA.alpha1AnaerobicThreshold { return Alpha1RouteColors.threshold }
        return Alpha1RouteColors.hard
    }

    /// Accumulates coordinates into runs of one colour. Each boundary fix is
    /// added to BOTH the closing and the opening segment so the polylines meet
    /// without a visible gap.
    private struct Alpha1SegmentBuilder {
        private var segments: [Alpha1Segment] = []
        private var coords: [CLLocationCoordinate2D] = []
        private var color: Color = .clear

        mutating func add(_ coord: CLLocationCoordinate2D, color newColor: Color) {
            if coords.isEmpty {
                color = newColor
            } else if newColor != color {
                coords.append(coord)
                segments.append(Alpha1Segment(coordinates: coords, color: color))
                coords = []
                color = newColor
            }
            coords.append(coord)
        }

        /// Ends the run at a join between recorded segments
        /// (`TrackSegments`): the next fix starts a new line, none joining it
        /// to the fix before.
        mutating func breakLine() {
            if !coords.isEmpty { segments.append(Alpha1Segment(coordinates: coords, color: color)) }
            coords = []
        }

        mutating func finish() -> [Alpha1Segment] {
            breakLine()
            return segments
        }
    }

    /// Local helper: compute a bounding region for a track. Named distinctly
    /// from the main file's `regionForTrack` so the extension compiles
    /// without a redeclaration collision.
    fileprivate func alpha1RegionForTrack(_ coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        MapBoundsHelper.region(for: coordinates)
    }
}

/// The α1 route's colours. Each band line is drawn over a black casing, so
/// its contrast is taken against black whatever the map shows beneath it, in
/// light or dark appearance. Wong's colour-blind-safe trio, already the
/// app's status palette, clears the WCAG 2.2 3:1 floor for graphics against
/// black: easy #009E73 at 6.1:1, threshold #E69F00 at 9.2:1, hard #D55E00 at
/// 5.5:1; the grey of a stretch with no reading yet is 11:1. The black casing
/// is far above 3:1 on the light map, and the bands themselves are bright on
/// the dark one.
private enum Alpha1RouteColors {
    static let easy = AppTheme.wongOptimal
    static let threshold = AppTheme.wongCaution
    static let hard = AppTheme.wongAttention
    static let noReading = Color(white: 0.75)
    static let casing = Color.black
}

private func bandLegend(color: Color, label: String) -> some View {
    HStack(spacing: 4) {
        RoundedRectangle(cornerRadius: 2)
            .fill(color)
            .frame(width: 14, height: 4)
        Text(label)
    }
}
