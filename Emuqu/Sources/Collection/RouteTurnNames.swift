import CoreLocation
import Foundation

/// The street each turn of a followed route goes onto. The route's polyline
/// only says "left in 0.4 mi"; the road graph the live "roads ahead" answer
/// reads (`RoadGraphService`, cached Overpass tiles) knows which named way
/// the point just past the turn lies on, so the coach can say "left onto Oak
/// Avenue". Looked up once per route, in the background, and kept by route
/// id; until the names arrive the turns are given without them.
@MainActor
enum RouteTurnNames {
    /// Names found, by route id and then by the turn's route point.
    private static var found: [UUID: [Int: String]] = [:]
    /// When each route was last looked up.
    private static var asked: [UUID: Date] = [:]
    /// A lookup that found no names (no road data reachable yet) is tried
    /// again after this long.
    private static let retryAfter: TimeInterval = 120

    /// The names known so far for `route`, starting the lookup the first
    /// time the route is asked about.
    static func names(for route: Route, roadGraph: RoadGraphService, now: Date = Date()) -> [Int: String] {
        let names = found[route.id] ?? [:]
        let due = asked[route.id].map { names.isEmpty && now.timeIntervalSince($0) > retryAfter } ?? true
        if due {
            asked[route.id] = now
            lookUp(route, roadGraph: roadGraph)
        }
        return names
    }

    private static func lookUp(_ route: Route, roadGraph: RoadGraphService) {
        let exits = WorkoutAIContextBuilder.routeTurnSteps(route: route, fromDistanceAlongMeters: -1, limit: .max).map { step in
            (step.midIdx, route.trackpoints[step.endIdx])
        }
        Task { @MainActor in
            found[route.id] = await names(of: exits, roadGraph: roadGraph)
        }
    }

    private static func names(of exits: [(Int, Route.Point)], roadGraph: RoadGraphService) async -> [Int: String] {
        var names: [Int: String] = [:]
        for (index, exit) in exits {
            names[index] = await roadName(at: exit, roadGraph: roadGraph)
        }
        return names
    }

    /// The named way the point lies on, from the road graph tile around it.
    nonisolated static func roadName(at point: Route.Point, roadGraph: RoadGraphService) async -> String? {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        guard let tile = await roadGraph.tile(for: location.coordinate) else { return nil }
        return RoadAwarenessEngine.snap(location: location, tile: tile, useBearing: false, userCourseDegrees: nil)?.segmentName
    }
}
