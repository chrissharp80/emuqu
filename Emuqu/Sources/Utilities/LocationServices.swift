// The container's location group, and the shared Overpass client its road-graph,
// trail and geocoding services are built around. Part of the composition root.

import Foundation
import os
import SwiftUI

/// Location, routes, trails and weather.
struct LocationServices: Sendable {
    let overrides: AppDependencies.Overrides

    var activeRouteSession: ActiveRouteSession {
        if let substitute = overrides.activeRouteSession { return substitute }
        return ActiveRouteSession.shared
    }
    var ambientLocationService: AmbientLocationService {
        if let substitute = overrides.ambientLocationService { return substitute }
        return AmbientLocationService.shared
    }
    @MainActor
    var breadcrumbRecorder: BreadcrumbRecorder {
        if let substitute = overrides.breadcrumbRecorder { return substitute }
        return BreadcrumbRecorder.shared
    }
    var breadcrumbStore: BreadcrumbStore {
        if let substitute = overrides.breadcrumbStore { return substitute }
        return BreadcrumbStore.shared
    }
    @MainActor
    var roadGeocodingService: RoadGeocodingService {
        if let substitute = overrides.roadGeocodingService { return substitute }
        return RoadGeocodingService.shared
    }
    var roadGraphService: RoadGraphService {
        if let substitute = overrides.roadGraphService { return substitute }
        return OverpassServices.roadGraph
    }
    @MainActor
    var savedRouteStore: SavedRouteStore {
        if let substitute = overrides.savedRouteStore { return substitute }
        return SavedRouteStore.shared
    }
    @MainActor
    var surroundingsPOIService: SurroundingsPOIService {
        if let substitute = overrides.surroundingsPOIService { return substitute }
        return SurroundingsPOIService.shared
    }
    var trailDiscoveryService: TrailDiscoveryService {
        if let substitute = overrides.trailDiscoveryService { return substitute }
        return OverpassServices.trailDiscovery
    }
    @MainActor
    var weatherService: WeatherService {
        if let substitute = overrides.weatherService { return substitute }
        return WeatherService.shared
    }
}

/// The two services that query OpenStreetMap's Overpass API, built around one
/// `OverpassClient` so its request spacing, back-off and reply cache apply to
/// the whole app rather than to each service. Each is built on first use.
private enum OverpassServices {
    static let client = OverpassClient()
    static let roadGraph = RoadGraphService(overpass: client)
    static let trailDiscovery = TrailDiscoveryService(overpass: client)
}

extension RoadGeocodingService {
    /// The app's geocoder, mirroring into the app's ambient location cache
    /// and finding cross-streets in the app's road graph.
    static let shared: RoadGeocodingService = RoadGeocodingService(
        ambientLocationService: .shared, roadGraph: OverpassServices.roadGraph
    )
}
