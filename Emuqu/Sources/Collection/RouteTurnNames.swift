import CoreLocation
import Foundation

/// The street each turn of a followed route goes onto. The route's polyline
/// only says "left in 0.4 mi"; the road graph the live "roads ahead" answer
/// reads (`RoadGraphService`, cached Overpass tiles) knows which named way
/// the point just past the turn lies on, so the coach can say "left onto Oak
/// Avenue". Looked up once per route, in the background; until the names
/// arrive the turns are given without them.
///
/// Owned by the workout's context builder (`WorkoutAIContextBuilder.turnNames`)
/// and holds the names of one route, the one last asked about: a workout
/// follows one route at a time, so asking about another starts over and the
/// state never grows past one route.
@MainActor
final class RouteTurnNames {
    /// The route the names belong to.
    private var routeId: UUID?
    /// Names found, by the turn's route point.
    private var found: [Int: String] = [:]
    /// When the route was last looked up.
    private var askedAt: Date?
    /// The lookup running for the route, if any.
    private var lookup: Task<Void, Never>?

    deinit {
        lookup?.cancel()
    }

    /// The names known so far for `route`, starting the lookup the first
    /// time the route is asked about, and again after
    /// `WorkoutConstants.turnNameRetrySec` while a lookup has found none.
    func names(for route: Route, roadGraph: RoadGraphService, now: Date = Date()) -> [Int: String] {
        if routeId != route.id { startOver(for: route.id) }
        let due = askedAt.map { found.isEmpty && now.timeIntervalSince($0) > WorkoutConstants.turnNameRetrySec } ?? true
        if due {
            askedAt = now
            lookUp(route, roadGraph: roadGraph)
        }
        return found
    }

    private func startOver(for id: UUID) {
        lookup?.cancel()
        lookup = nil
        (routeId, found, askedAt) = (id, [:], nil)
    }

    private func lookUp(_ route: Route, roadGraph: RoadGraphService) {
        let exits = WorkoutAIContextBuilder.routeTurnSteps(route: route, fromDistanceAlongMeters: -1, limit: .max).map { step in
            (step.midIdx, route.trackpoints[step.endIdx])
        }
        let id = route.id
        lookup?.cancel()
        lookup = Task { [weak self] in
            let names = await Self.names(of: exits, roadGraph: roadGraph)
            guard !Task.isCancelled, let self, self.routeId == id else { return }
            self.found = names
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
