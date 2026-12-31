// The pre-flight route card when a route is picked: name, distance, ascent and a map preview.

import CoreLocation
import MapKit
import SwiftUI

struct BoundRouteSummary: View {
    let route: Route

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            mapPreview
                .frame(height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 14) {
                Label(distanceLabel, systemImage: "ruler")
                Label(ascentLabel, systemImage: "mountain.2.fill")
                Label(String(localized: "\(route.climbs.count) climbs", bundle: LanguageManager.appBundle), systemImage: "arrow.up.right")
            }
            .font(.caption2)
            .foregroundStyle(AppTheme.textSecondary)
            Text(route.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
        }
    }

    private var distanceLabel: String {
        UnitsPreferenceStore.current.resolved.formatDistance(meters: route.totalDistanceMeters)
    }

    private var ascentLabel: String {
        "↑" + UnitsPreferenceStore.current.resolved.formatElevation(meters: route.totalAscentMeters)
    }

    @ViewBuilder
    private var mapPreview: some View {
        let coords = route.trackpoints.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        if coords.count >= 2 {
            // One line per segment: no line across a join (`TrackSegments`).
            let segments = TrackSegments.split(coords, starts: route.segmentStarts)
            Map(initialPosition: .region(region(for: coords)), interactionModes: []) {
                routeLines(segments)
            }
            .allowsHitTesting(false)
        } else {
            Color.gray.opacity(0.2)
        }
    }

    @MapContentBuilder
    private func routeLines(_ segments: [[CLLocationCoordinate2D]]) -> some MapContent {
        ForEach(segments.indices, id: \.self) { index in
            MapPolyline(coordinates: segments[index])
                .stroke(AppTheme.fitnessAccent, lineWidth: 3)
        }
    }

    private func region(for coords: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        MapBoundsHelper.region(for: coords, paddingFactor: 1.4, minimumDelta: 0.005)
    }
}
