// One discovered trail in the trail sheet's Discover tab, with its map preview.

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

struct TrailRow: View {
    let trail: TrailDiscoveryService.DiscoveredTrail
    let userLocation: CLLocation?
    let onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            trailTitleRow
            trailStatsRow
            mapPreview
                .frame(height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            useThisTrailButton
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var trailTitleRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(trail.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                trailDescriptor
            }
            Spacer()
            difficultyBadge
        }
    }

    @ViewBuilder
    private var trailDescriptor: some View {
        if let descriptor = trail.descriptor {
            Text(descriptor)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
    }

    private var trailStatsRow: some View {
        HStack(spacing: 14) {
            Label(lengthLabel, systemImage: "ruler")
            distanceFromUserLabel
        }
        .font(.caption2)
        .foregroundStyle(AppTheme.textSecondary)
    }

    @ViewBuilder
    private var distanceFromUserLabel: some View {
        if let userLocation {
            Label(distanceLabel(from: userLocation), systemImage: "location")
        }
    }

    private var useThisTrailButton: some View {
        Button(action: onPick) {
            HStack {
                Image(systemName: "arrow.forward.circle.fill")
                Text(String(localized: "Use this trail", bundle: LanguageManager.appBundle))
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(AppTheme.terracotta.opacity(0.12))
            .foregroundStyle(AppTheme.terracotta)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private var lengthLabel: String {
        let units = UnitsPreferenceStore.current.resolved
        return units.formatDistance(meters: trail.lengthMeters)
    }

    private func distanceLabel(from loc: CLLocation) -> String {
        let units = UnitsPreferenceStore.current.resolved
        let dist = trail.distanceFrom(loc)
        return String(localized: "\(units.formatDistance(meters: dist)) away", bundle: LanguageManager.appBundle)
    }

    private var difficultyBadge: some View {
        let color = DiscoverTrailsView.difficultyColor(trail.difficulty)
        return Text(trail.difficulty.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var mapPreview: some View {
        // SwiftUI Map with the trail polyline overlaid. Camera fits
        // automatically via `bounds(for:)` on the coordinate set.
        let region = mapRegion()
        Map(initialPosition: .region(region), interactionModes: []) {
            MapPolyline(coordinates: trail.trackpoints)
                .stroke(AppTheme.terracotta, lineWidth: 3)
        }
        .allowsHitTesting(false)
    }

    private func mapRegion() -> MKCoordinateRegion {
        let lats = trail.trackpoints.map(\.latitude)
        let lons = trail.trackpoints.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max()
        else {
            return MKCoordinateRegion(
                center: trail.centerCoord,
                span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
            )
        }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * 1.4, 0.005),
                longitudeDelta: max((maxLon - minLon) * 1.4, 0.005)
            )
        )
    }
}
