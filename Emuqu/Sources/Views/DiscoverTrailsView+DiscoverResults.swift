// The Discover tab: the search button and location prompt, the result rows
// and error banner, and picking a trail (which also saves it to the library).

@preconcurrency import CoreLocation
import MapKit
import SwiftUI

extension DiscoverTrailsView {
    @ViewBuilder
    var locationPrompt: some View {
        if tab == .findNew {
            discoverIntro
        } else {
            savedIntro
        }
    }

    @ViewBuilder
    var searchButton: some View {
        if tab == .findNew {
            Button {
                runSearch()
            } label: {
                bodyLabel
            }
            .buttonStyle(.plain)
            .disabled(isSearching || currentLocation == nil)
        }
    }

    @ViewBuilder
    var errorNotice: some View {
        if let err = errorText {
            errorBanner(err)
        }
    }

    @ViewBuilder
    var discoverResults: some View {
        if tab == .findNew {
            discoverResultRows
            if currentLocation == nil {
                locationHint
            }
        } else {
            savedRoutesList
        }
    }

    @ViewBuilder
    private var discoverResultRows: some View {
        if !results.isEmpty {
            Text(String(localized: "Results", bundle: LanguageManager.appBundle))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.textPrimary)
                .padding(.top, 4)
            ForEach(filteredDiscoverResults) { trail in
                discoverRow(trail)
            }
        }
    }

    private func discoverRow(_ trail: TrailDiscoveryService.DiscoveredTrail) -> some View {
        TrailRow(
            trail: trail,
            userLocation: currentLocation,
            onPick: { pickTrail(trail) }
        )
    }

    private var bodyLabel: some View {
        HStack {
            if isSearching {
                ProgressView().tint(.white)
                Text(String(localized: "Searching…", bundle: LanguageManager.appBundle))
            } else {
                Image(systemName: "magnifyingglass")
                Text(String(localized: "Search trails near me", bundle: LanguageManager.appBundle))
            }
        }
        .font(.subheadline.weight(.medium))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(AppTheme.terracotta)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Discover results filtered by length only. The Overpass query
    /// carries no elevation (that would need a separate DEM lookup per
    /// trail), so the ascent sliders don't apply to discovered trails.
    private var filteredDiscoverResults: [TrailDiscoveryService.DiscoveredTrail] {
        let lengths = lengthBounds
        return results.filter { Self.contains(lengths, $0.lengthMeters / 1_000) }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.caption)
                .foregroundStyle(AppTheme.textPrimary)
            Spacer()
        }
        .padding(12)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func pickTrail(_ trail: TrailDiscoveryService.DiscoveredTrail) {
        // Convert OSM coords → CLLocation track → Route. Use the trail's
        // workout-side sport so SavedRoute matching scopes correctly.
        let track = trail.trackpoints.map {
            CLLocation(latitude: $0.latitude, longitude: $0.longitude)
        }
        let route = Route.fromGPX(name: trail.name, track: track)
        saveToLibrary(trail, track: track, route: route)
        onTrailPicked(route)
        dismiss()
    }

    /// Save to library FIRST so road-name enrichment fires before the user
    /// has even started the workout. The recogniser's bidirectional matching
    /// will then pick this trail up automatically on future runs. A trail
    /// already in the library — the same OSM way picked on an earlier search,
    /// so the same encoded polyline — is not added again.
    private func saveToLibrary(_ trail: TrailDiscoveryService.DiscoveredTrail, track: [CLLocation], route: Route) {
        guard let polyline = WorkoutAnalyzer.encodePolyline(track: track),
              !savedRouteStore.routes.contains(where: { $0.encodedPolyline == polyline }),
              let saved = makeSavedRoute(name: trail.name, sport: trail.activity.workoutSport, polyline: polyline, route: route)
        else { return }
        guard savedRouteStore.add(saved) else {
            debugLog("[DiscoverTrails] Trail not added to the route library: the library can't be read right now", level: .warning)
            return
        }
        savedRouteStore.enrichWithRoadNames(routeID: saved.id, geocoder: dependencies.location.roadGeocodingService)
    }

    private func makeSavedRoute(name: String, sport: Sport, polyline: Data, route: Route) -> SavedRoute? {
        SavedRoute(
            id: UUID(),
            name: name,
            createdAt: Date(),
            sport: sport,
            encodedPolyline: polyline,
            totalDistanceMeters: route.totalDistanceMeters,
            totalAscentMeters: route.totalAscentMeters,
            totalDescentMeters: route.totalDescentMeters,
            climbCount: route.climbs.count,
            enrichedClimbs: nil,  // populated by enrichWithRoadNames after add()
            routeFromAppleHealth: false
        )
    }
}
