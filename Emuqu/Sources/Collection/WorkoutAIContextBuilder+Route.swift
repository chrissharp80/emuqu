// The route the workout follows: auto-detecting a saved route, progress
// along it, the climbs and turns ahead, and its live topology snapshot.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutAIContextBuilder {
    /// Recognise a route the user has explicitly saved to their library.
    /// Match is direction-agnostic: a saved "Daily 1" loop matches whether
    /// the user is walking it the same way as the day they saved it OR in
    /// reverse. Sets `routeGuidance.planned` + the direction flag so the banner +
    /// AI coach speak about it correctly. Runs first at
    /// `RouteLibrary.detectionTriggerMeters` of GPS distance, then, while
    /// nothing matches, after each further stretch of that length, so a loop
    /// joined after a warm-up leg is still recognised. The distance is the
    /// one the location manager keeps as fixes arrive, so the ticks between
    /// attempts cost nothing; measuring the whole track each second did not.
    ///
    /// We deliberately do NOT auto-mine random history — only the user's
    /// curated saved library. Surprise auto-binds against random old
    /// workouts created false positives in earlier iterations and made
    /// the "what is the app doing right now" question harder to answer.
    func attemptAutoRouteDetection(sport: Sport) {
        let traveled = sensors.location.distanceMeters
        guard traveled >= max(RouteLibrary.detectionTriggerMeters, routeGuidance.nextDetectionAtMeters) else { return }

        routeGuidance.nextDetectionAtMeters = traveled + RouteLibrary.detectionTriggerMeters
        guard let match = RouteLibrary.findMatch(
            currentTrack: sensors.location.track,
            sport: sport,
            store: services.savedRouteStore
        ) else {
            return
        }
        var bound = match.route
        bound.fromAppleHealth = match.savedRoute.mayBeFromAppleHealth
        routeGuidance.planned = bound
        routeGuidance.savedRouteId = match.savedRoute.id
        routeGuidance.wasAutoDetected = true
        routeGuidance.direction = match.direction
        debugLog("[WorkoutRecorder] auto-bound saved route \(match.savedRoute.id.uuidString.prefix(8)) \(match.direction == .reverse ? "(reverse)" : "") fit \(Int(match.meanFitMeters.rounded())) m")
    }

    /// Projects `location` onto `route`, continuing from the last tick's point.
    func routeProgress(at location: CLLocation, on route: Route) -> RouteProgress? {
        let progress = RouteProgress.compute(
            currentLocation: location, route: route, previousIndex: routeGuidance.lastProgressIndex
        )
        if let progress { routeGuidance.lastProgressIndex = progress.nearestPointIndex }
        return progress
    }

    /// Project the user's current GPS position onto the bound route and
    /// return the next climb's distance + grade. Returns nil when no route
    /// is bound, the user is too far off-course to project, or no climb
    /// remains ahead. This populates `WorkoutAIContext.upcomingClimb`,
    /// which the trigger engine (and the LLM context) can read to fire
    /// pre-emptive cues like "big climb in 400 m, save power".
    func computeUpcomingClimb(currentLocation: CLLocation?) -> WorkoutAIContext.UpcomingClimb? {
        guard let route = routeGuidance.planned, let loc = currentLocation else { return nil }
        guard let progress = routeProgress(at: loc, on: route) else { return nil }
        guard let next = progress.nextClimb,
              let distance = progress.metersToNextClimb,
              distance < 2_000  // only flag climbs within 2 km — beyond that the cue is useless
        else { return nil }
        return WorkoutAIContext.UpcomingClimb(
            distanceMeters: distance,
            gradePercent: next.averageGradePercent,
            lengthMeters: next.lengthMeters,
            gainMeters: next.gainMeters
        )
    }

    /// Build the rich RouteTopology snapshot — every climb the AI coach
    /// should know about ahead, total ascent remaining, peak altitude,
    /// steepest grade. Returns nil when no route is bound or we can't
    /// project the user's position onto it. Cheap to compute (one
    /// linear scan over a few hundred trackpoints).
    ///
    /// Turns ahead walk the polyline from the user's current position and flag
    /// bearing changes ≥30° within ~30 m windows, capped at 5.
    func computeRouteTopology(currentLocation: CLLocation?) -> WorkoutAIContext.RouteTopology? {
        guard let route = routeGuidance.planned, let loc = currentLocation,
              let progress = routeProgress(at: loc, on: route)
        else { return nil }
        let climbsAhead = Self.climbsAhead(on: route, pastDistance: progress.distanceAlongMeters)
        let onClimb = Self.climbInProgress(on: route, pastDistance: progress.distanceAlongMeters)
        let altitudes = route.trackpoints.map(\.altitudeMeters)
        let routeMax = altitudes.max() ?? 0
        return WorkoutAIContext.RouteTopology(
            climbsAhead: climbsAhead,
            totalAscentRemainingMeters: climbsAhead.reduce(onClimb?.remainingGainMeters ?? 0) { $0 + $1.gainMeters },
            peakAltitudeMeters: routeMax,
            altitudeAboveRouteMinMeters: max(0, loc.altitude - (altitudes.min() ?? 0)),
            steepestGradeAheadPercent: (climbsAhead.map(\.gradePercent) + [onClimb?.gradePercent].compactMap { $0 }).max(),
            metersToPeak: Self.metersToPeak(route: route, altitudes: altitudes, routeMax: routeMax, progress: progress),
            turnsAhead: Self.computeUpcomingTurns(
                route: route, fromDistanceAlongMeters: progress.distanceAlongMeters, roadNames: turnNames.names(for: route, roadGraph: services.roadGraphService)
            )
        )
    }

    /// Climbs queue — everything ahead, capped at
    /// `WorkoutConstants.climbsAheadLimit` to keep the AI context budget
    /// manageable. Most loops have 1–3 climbs anyway.
    private static func climbsAhead(on route: Route, pastDistance: Double) -> [WorkoutAIContext.UpcomingClimb] {
        route.climbs
            .filter { $0.startDistanceMeters > pastDistance }
            .prefix(WorkoutConstants.climbsAheadLimit)
            .map { climb in
                WorkoutAIContext.UpcomingClimb(
                    distanceMeters: max(0, climb.startDistanceMeters - pastDistance),
                    gradePercent: climb.averageGradePercent,
                    lengthMeters: climb.lengthMeters,
                    gainMeters: climb.gainMeters,
                    roadName: climb.roadName
                )
            }
    }

    /// The climb the user is part-way up, if any: its gain pro-rated to the
    /// length still ahead, and its grade. `climbsAhead` lists only climbs
    /// that start beyond the user, so without this the ascent remaining and
    /// the steepest grade ahead left out the rest of the current climb.
    private static func climbInProgress(on route: Route, pastDistance: Double) -> (remainingGainMeters: Double, gradePercent: Double)? {
        guard let climb = route.climbs.first(where: { $0.startDistanceMeters <= pastDistance && pastDistance < $0.endDistanceMeters }),
              climb.lengthMeters > 0 else { return nil }
        let shareAhead = (climb.endDistanceMeters - pastDistance) / climb.lengthMeters
        return (climb.gainMeters * shareAhead, climb.averageGradePercent)
    }

    /// Distance from the user's projected position to the route's high point.
    private static func metersToPeak(
        route: Route,
        altitudes: [Double],
        routeMax: Double,
        progress: RouteProgress
    ) -> Double {
        let peakIdx = altitudes.firstIndex(where: { $0 == routeMax }) ?? 0
        let peakAlongMeters = peakIdx < route.cumulativeDistanceMeters.count
            ? route.cumulativeDistanceMeters[peakIdx]
            : 0
        return peakAlongMeters - progress.distanceAlongMeters
    }

    /// Walk the route polyline from `fromDistanceAlongMeters` and detect
    /// up to 5 upcoming meaningful direction changes. A "turn" is a
    /// point where the bearing into the segment differs from the
    /// bearing out of the segment by ≥30°. We sample bearings over
    /// roughly-15 m windows (3-4 trackpoints typically) so single-point
    /// GPS noise doesn't register as a turn. Below 30° it's drift.
    ///
    /// After a turn is recorded we skip past it before looking for the next,
    /// so a long sweeping curve isn't double-counted. No bearing is taken
    /// across a join between recorded segments (`Route.segmentStart(in:)`):
    /// the line between them was never walked, so the search resumes at the
    /// next segment's first point.
    ///
    /// Defensive bound. `cumulativeDistanceMeters` is
    /// documented as parallel to `trackpoints` but the contract isn't
    /// enforced. The SHORTER count drives all index operations so
    /// a corrupt route (older saved data, partial decode) can't
    /// out-of-bounds-crash here on the workout-start tick path.
    ///
    /// `roadNames` (keyed by a turn's route point, `RouteTurnNames`) names
    /// the street each turn goes onto, where it is known. A scan started
    /// elsewhere on the route steps through other points, so a name is
    /// matched to the turn within `WorkoutConstants.turnNameMatchMeters`
    /// along the route. At most `WorkoutConstants.turnsAheadLimit` turns.
    static func computeUpcomingTurns(
        route: Route,
        fromDistanceAlongMeters startDistance: Double,
        roadNames: [Int: String] = [:]
    ) -> [WorkoutAIContext.UpcomingTurn] {
        let dists = route.cumulativeDistanceMeters
        let named = roadNames.compactMap { index, name in dists.indices.contains(index) ? (dists[index], name) : nil }
        return routeTurnSteps(route: route, fromDistanceAlongMeters: startDistance, limit: WorkoutConstants.turnsAheadLimit).map { step in
            let along = dists[step.midIdx]
            let name = named.filter { abs($0.0 - along) <= WorkoutConstants.turnNameMatchMeters }.min { abs($0.0 - along) < abs($1.0 - along) }?.1
            return Self.upcomingTurn(step, dists: dists, startDistance: startDistance, roadName: name)
        }
    }

    /// Every turn of the route past `startDistance`, up to `limit`: its
    /// route point, the point ~15 m past it and the bearing change.
    static func routeTurnSteps(route: Route, fromDistanceAlongMeters startDistance: Double, limit: Int) -> [(midIdx: Int, endIdx: Int, delta: Double)] {
        let pts = route.trackpoints
        let dists = route.cumulativeDistanceMeters
        let safeCount = min(pts.count, dists.count)
        // Start from the first trackpoint past the user's current position.
        guard safeCount >= 4,
              let rawStartIdx = dists.firstIndex(where: { $0 > startDistance }),
              rawStartIdx < safeCount
        else { return [] }
        var turns: [(midIdx: Int, endIdx: Int, delta: Double)] = []
        var i = rawStartIdx
        while i < safeCount - 2, turns.count < limit {
            guard let step = turnStep(from: i, pts: pts, dists: dists, safeCount: safeCount) else { break }
            if let join = route.segmentStart(in: (i + 1) ... step.endIdx) { i = join; continue }
            let isTurn = abs(step.delta) >= 30
            if isTurn { turns.append(step) }
            i = isTurn ? step.endIdx : step.midIdx
        }
        return turns
    }

    private static func upcomingTurn(
        _ step: (midIdx: Int, endIdx: Int, delta: Double),
        dists: [Double],
        startDistance: Double,
        roadName: String?
    ) -> WorkoutAIContext.UpcomingTurn {
        WorkoutAIContext.UpcomingTurn(
            distanceMeters: max(0, dists[step.midIdx] - startDistance),
            bearingChangeDegrees: step.delta,
            direction: WorkoutGeometry.turnLabel(deltaDegrees: step.delta),
            ontoRoadName: roadName
        )
    }

    /// One ~15 m in / ~15 m out bearing comparison starting at `i`. Nil when
    /// the route runs out before both windows can be measured.
    private static func turnStep(
        from i: Int,
        pts: [Route.Point],
        dists: [Double],
        safeCount: Int
    ) -> (midIdx: Int, endIdx: Int, delta: Double)? {
        guard let midIdx = WorkoutGeometry.nextIndex(after: i, atDistance: 15, in: dists), midIdx < safeCount,
              let endIdx = WorkoutGeometry.nextIndex(after: midIdx, atDistance: 15, in: dists), endIdx < safeCount
        else { return nil }
        let bearingIn = WorkoutGeometry.bearing(from: pts[i], to: pts[midIdx])
        let bearingOut = WorkoutGeometry.bearing(from: pts[midIdx], to: pts[endIdx])
        return (midIdx, endIdx, WorkoutGeometry.signedBearingDelta(from: bearingIn, to: bearingOut))
    }

    /// Map the trigger-engine RouteTopology onto the LiveWorkoutSnapshot's
    /// flavour. Two structs because the trigger engine and the AI fact
    /// catalog have different audiences: the engine sees structured Swift
    /// types; the catalog needs Codable for JSON serialization to the
    /// model. Same data, two skins.
    func liveRouteTopologySnapshot(currentLocation: CLLocation?) -> AssistantContext.LiveWorkoutSnapshot.RouteTopologySnapshot? {
        guard let topo = computeRouteTopology(currentLocation: currentLocation) else { return nil }
        return AssistantContext.LiveWorkoutSnapshot.RouteTopologySnapshot(
            climbsAhead: topo.climbsAhead.map {
                .init(
                    distanceToStartMeters: $0.distanceMeters, lengthMeters: $0.lengthMeters,
                    gainMeters: $0.gainMeters, gradePercent: $0.gradePercent, roadName: $0.roadName
                )
            },
            totalAscentRemainingMeters: topo.totalAscentRemainingMeters,
            peakAltitudeMeters: topo.peakAltitudeMeters,
            altitudeAboveRouteMinMeters: topo.altitudeAboveRouteMinMeters,
            steepestGradeAheadPercent: topo.steepestGradeAheadPercent,
            metersToPeak: topo.metersToPeak,
            turnsAhead: topo.turnsAhead.map {
                .init(distanceMeters: $0.distanceMeters, bearingChangeDegrees: $0.bearingChangeDegrees, direction: $0.direction, ontoRoadName: $0.ontoRoadName)
            }
        )
    }
}
