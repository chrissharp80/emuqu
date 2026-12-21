// The live workout's route map: one persistent Map whose camera follows the
// track, with the waiting-for-fix placeholder and accuracy badge as overlays.

import CoreLocation
import MapKit
import SwiftUI

// MARK: - Stable Map Card
//
// Single Map instance whose camera is owned by @State. Updates are applied
// as *camera moves* on the same Map rather than as new Map construction,
// which fixes both the visible flicker ("screen shifting between map and
// something else") and the battery drain (MKMapView teardown is not cheap).
//
// Placeholder and polyline live as overlays on the same frame so the card's
// footprint never changes size — users mid-workout shouldn't see layout
// jumps.
struct StableMapCard: View {
    let track: [CLLocation]
    let accuracy: CLLocationAccuracy?

    @State private var position: MapCameraPosition = .automatic
    /// Tracks how many coordinates we've seen so we only update the camera
    /// when the track grows meaningfully, not every tick. Keeps the map
    /// from panning with every GPS sample.
    @State private var lastFramedCount: Int = 0
    /// The track's coordinates, kept in step with `track` by `syncCoordinates`
    /// on each new fix, so a body pass (about once a second) does not remap
    /// the whole route.
    @State private var coordinates: [CLLocationCoordinate2D] = []

    var body: some View {
        ZStack {
            mapBackdrop
            if track.isEmpty {
                waitingForFixPlaceholder
            } else {
                liveRouteMap
            }
        }
        .frame(height: 180)
        .overlay(alignment: .topTrailing) { gpsAccuracyBadge }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // Keyed on the newest fix, not the count: a seed fix replaced by the
        // first accurate one keeps the count at 1 but must still reframe.
        // `.onAppear` frames a track that is already there when the card mounts.
        .onChange(of: track.last?.timestamp) { _, _ in trackChanged() }
        .onAppear { trackChanged() }
    }

    private func trackChanged() {
        syncCoordinates()
        reframe()
    }

    /// The track only grows once it has two fixes, so only the new tail is
    /// mapped then; a first fix replacing the seed, or a track that did not
    /// grow, is mapped whole.
    private func syncCoordinates() {
        if coordinates.count > 1, track.count > coordinates.count {
            coordinates.append(contentsOf: track[coordinates.count...].map(\.coordinate))
        } else {
            coordinates = track.map(\.coordinate)
        }
    }

    /// Always present so the card height never shifts while GPS is still
    /// looking for a fix.
    private var mapBackdrop: some View {
        // Background frame is always present so height never shifts.
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(AppTheme.cardBackground)
            .frame(height: 180)
    }

    private var waitingForFixPlaceholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "location.magnifyingglass")
                .font(.title2)
                .foregroundStyle(AppTheme.textTertiary)
                .accessibilityHidden(true)
            Text(String(localized: "Waiting for GPS fix…", bundle: LanguageManager.appBundle))
                .font(.caption)
                .foregroundStyle(AppTheme.textSecondary)
            Text(String(localized: "Outdoor sky view improves accuracy", bundle: LanguageManager.appBundle))
                .font(.caption2)
                .foregroundStyle(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(String(localized: "Waiting for GPS fix", bundle: LanguageManager.appBundle)))
    }

    private var liveRouteMap: some View {
        Map(position: $position) {
            if coordinates.count >= 2 {
                MapPolyline(coordinates: coordinates)
                    .stroke(AppTheme.fitnessAccent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            if let last = coordinates.last {
                Marker("", coordinate: last)
                    .tint(coordinates.count >= 2 ? AppTheme.primary : AppTheme.sage)
            }
        }
        .mapStyle(.standard(elevation: .flat))
        .frame(height: 180)
        .accessibilityLabel(Text(String(localized: "Live workout route map", bundle: LanguageManager.appBundle)))
    }

    @ViewBuilder
    private var gpsAccuracyBadge: some View {
        if let acc = accuracy, acc > 20 {
            Text(String(localized: "GPS ±\(Int(acc.rounded()))m", bundle: LanguageManager.appBundle))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.55)))
                .foregroundStyle(.white)
                .padding(6)
                .accessibilityLabel(Text(String(localized: "GPS accuracy plus or minus \(Int(acc.rounded())) metres", bundle: LanguageManager.appBundle)))
        }
    }

    /// Reframe only when the track has grown meaningfully (first fix, then
    /// every +10 points) so the camera does not jitter with every 1-Hz GPS
    /// sample. A single-point track reframes on every new fix (the seed is
    /// replaced by a real one), and a track that shrank (replaced) frames
    /// afresh. The user can still pan manually — position is only reset on
    /// these bulk updates.
    private func reframe() {
        let newCount = track.count
        guard newCount > 0, Self.shouldReframe(count: newCount, lastFramed: lastFramedCount) else { return }
        lastFramedCount = newCount
        if newCount >= 2 {
            position = .region(Self.regionForTrack(coordinates))
        } else if let last = track.last?.coordinate {
            position = .region(MKCoordinateRegion(
                center: last,
                latitudinalMeters: 200,
                longitudinalMeters: 200
            ))
        }
    }

    private static func shouldReframe(count: Int, lastFramed: Int) -> Bool {
        lastFramed == 0 || count == 1 || count < lastFramed || count - lastFramed >= 10
    }

    private static func regionForTrack(_ coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        MapBoundsHelper.region(for: coordinates)
    }
}
