// The hero's route trace: the GPS polyline drawn as a stroke, fitted to its
// box on one scale for both axes.

import Charts
import CoreLocation
import SwiftUI

extension FitnessStrapSection {
    /// Small visual hook — GPS polyline rendered as a stroke on a tight
    /// bounding box. Not a real map tile (too expensive to load on
    /// every hero render); a quick line trace communicates "you ran a
    /// loop / out-and-back / point-to-point" at a glance.
    @ViewBuilder
    func heroPolylinePreview(route: [CLLocation], starts: [Int] = []) -> some View {
        if route.count >= 2 {
            polylineTrace(coords: route.map(\.coordinate), starts: starts)
        }
    }

    /// No line is traced across a join between recorded segments (`starts`).
    private func polylineTrace(coords: [CLLocationCoordinate2D], starts: [Int]) -> some View {
        GeometryReader { geo in
            Path { Self.tracePolyline(&$0, coords: coords, starts: starts, in: geo.size) }
                .stroke(AppTheme.fitnessAccent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 64)
        .padding(.vertical, 2)
    }

    /// `decoded.count >= 2` upstream guarantees non-empty, but
    /// force-unwrap is a spec finding. Use guard so any future change to the
    /// gate condition can't introduce a crash here.
    private static func tracePolyline(_ path: inout Path, coords: [CLLocationCoordinate2D], starts: [Int], in size: CGSize) {
        guard let fit = RouteThumbnailFit(coords: coords, size: size) else { return }
        for (i, c) in coords.enumerated() {
            let p = fit.point(c)
            if i == 0 || starts.contains(i) { path.move(to: p) } else { path.addLine(to: p) }
        }
    }

    /// One scale for both axes, with longitude shrunk by cos(latitude) so a
    /// degree east and a degree north cover the same ground, and the route
    /// centred in the box. Stretching each axis to fill the box separately
    /// turned a narrow out-and-back into a wide zig-zag.
    private struct RouteThumbnailFit {
        let minLat: Double, maxLat: Double, minLon: Double
        let lonScale: Double, scale: Double, offsetX: Double, offsetY: Double

        init?(coords: [CLLocationCoordinate2D], size: CGSize) {
            let lats = coords.map(\.latitude), lons = coords.map(\.longitude)
            guard let minLat = lats.min(), let maxLat = lats.max(),
                  let minLon = lons.min(), let maxLon = lons.max()
            else { return nil }
            self.minLat = minLat
            self.maxLat = maxLat
            self.minLon = minLon
            lonScale = cos((minLat + maxLat) / 2 * .pi / 180)
            let width = max(0.0001, (maxLon - minLon) * lonScale)
            let height = max(0.0001, maxLat - minLat)
            scale = min(Double(size.width) / width, Double(size.height) / height)
            offsetX = (Double(size.width) - width * scale) / 2
            offsetY = (Double(size.height) - height * scale) / 2
        }

        func point(_ c: CLLocationCoordinate2D) -> CGPoint {
            CGPoint(
                x: offsetX + (c.longitude - minLon) * lonScale * scale,
                y: offsetY + (maxLat - c.latitude) * scale
            )
        }
    }
}
