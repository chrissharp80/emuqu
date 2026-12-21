import CoreLocation
import Foundation
import MapKit
import os

// MARK: - ActiveRouteSession
//
// Continuous turn-by-turn for the AI's `directions.routeTo`
// tool. The tool alone returns the FIRST 1–3 step instructions and
// stops — useful as an opening narration but worthless as the user
// walks. This service holds an active `MKRoute` in memory and tracks
// which step the user is currently on, so a follow-up question
// ("what's next?", "did I miss the turn?") can be answered against
// the user's actual position.
//
// **Lifecycle.** One active session at a time. `engage(...)` stores a
// route + destination. `currentStep(for:)` is queried per-fix (or per
// AI tool call) and returns the most relevant upcoming step + distance.
// `disengage()` clears it. The service is offline-once-engaged: once
// `MKDirections.calculate()` returns, the polyline + step list live
// fully in memory; no further network is required to answer "what's
// my next turn".
//
// **Step matching.** A route's steps each have a `polyline` covering a
// segment. Naive "closest-step-by-distance" works fine for foot pace —
// at <2 m/s, the user advances through one step every ~30 s, much
// slower than our 25 m / 60 s reverse-geocode tick. For driving we'd
// want a tighter geometric off-route check; foot-mode users notice
// "you missed the turn" via the arrow and visual world long before an
// app does, so we keep it simple here.
//
// **Thread safety.** Every mutable field lives in one `RouteState` value
// behind an `OSAllocatedUnfairLock`, so the voice coach's per-fix calls and the
// assistant's reads can come from any thread. Steps hold plain coordinates
// rather than `MKPolyline`, which is not Sendable.

final class ActiveRouteSession: Sendable {
    static let shared = ActiveRouteSession()

    /// Internal step abstraction. Decouples the session from
    /// `MKRouteStep` so synthetic step lists (built from a saved
    /// route's track by `SavedRouteStepBuilder`) can engage the
    /// same session as MKDirections-backed routes. Both code paths
    /// converge here.
    ///
    /// Exists so saved-route navigation can fire the
    /// same TurnAlertEngine / TurnMarkerEngine that
    /// `directions.routeTo` already drives.
    struct InternalStep: Sendable {
        let instructions: String
        let distance: CLLocationDistance
        /// The step's path, in order. Empty when the step has no geometry.
        let coordinates: [CLLocationCoordinate2D]
    }

    private let state = OSAllocatedUnfairLock(initialState: RouteState())

    private init() {}

    /// Engage a new MKDirections-backed turn-by-turn session.
    /// Replaces any previously-engaged session. Internally
    /// normalizes MKRoute.steps into the same `InternalStep` shape
    /// the saved-route path uses.
    func engage(
        route: MKRoute,
        destinationLabel: String,
        destinationCoord: CLLocationCoordinate2D
    ) {
        let normalized = route.steps.map {
            InternalStep(instructions: $0.instructions, distance: $0.distance, polyline: $0.polyline)
        }
        engageInternal(
            steps: normalized,
            totalDistance: route.distance,
            totalDuration: route.expectedTravelTime,
            destinationLabel: destinationLabel,
            destinationCoord: destinationCoord
        )
    }

    /// Engage a synthetic step list (e.g. from a saved route's
    /// track). Same downstream behaviour as the MKDirections
    /// path — `currentStep(for:)`, `snapshot()`, and the alert /
    /// marker engines see no difference. `fromAppleHealth` when the track
    /// is, or may be, a route read from Apple Health (`SavedRoute.mayBeFromAppleHealth`).
    func engageSyntheticRoute(
        steps: [InternalStep],
        totalDistance: CLLocationDistance,
        totalDuration: TimeInterval,
        destinationLabel: String,
        destinationCoord: CLLocationCoordinate2D,
        fromAppleHealth: Bool = false
    ) {
        engageInternal(
            steps: steps,
            totalDistance: totalDistance,
            totalDuration: totalDuration,
            destinationLabel: destinationLabel,
            destinationCoord: destinationCoord,
            fromAppleHealth: fromAppleHealth
        )
    }

    private func engageInternal(
        steps: [InternalStep],
        totalDistance: CLLocationDistance,
        totalDuration: TimeInterval,
        destinationLabel: String,
        destinationCoord: CLLocationCoordinate2D,
        fromAppleHealth: Bool = false
    ) {
        let engaged = RouteState(
            steps: steps,
            totalDistance: totalDistance,
            totalDuration: totalDuration,
            destinationLabel: destinationLabel,
            destinationCoord: destinationCoord,
            engagedAt: Date(),
            fromAppleHealth: fromAppleHealth
        )
        state.withLock { $0 = engaged }
    }

    /// Drop the active session. Called by the assistant's
    /// `directions.clear` action ("never mind") and by Delete All My Data.
    /// Engaging a new route replaces the session without it, and arriving
    /// does not drop it: the route stays engaged (and evaluated by the
    /// voice coach) until it is cleared or the app relaunches.
    func disengage() {
        state.withLock { $0 = RouteState() }
    }

    /// Public read of the engaged route's metadata. nil when no
    /// session is engaged.
    func snapshot() -> Snapshot? {
        state.withLock { $0.snapshot() }
    }

    /// The "upcoming" step is the one AFTER what the user is currently
    /// traversing — that's the instruction they need ("turn right onto
    /// Oak in 200 ft"). On the last step, that IS the destination, and the
    /// distance to it is the distance to the route's end.
    ///
    /// This is the voice coach's call: the step index and the departure
    /// flag move with `location`. A reader that only reports the route (an
    /// assistant tool) uses `peekStep(for:)`.
    func currentStep(for location: CLLocation) -> StepResult? {
        state.withLock { route in
            guard let progress = route.fixProgress(at: location) else { return nil }
            route.currentStepIndex = progress.stepIndex
            route.hasLeftEnd = progress.hasLeftEnd
            return route.stepResult(at: location, progress: progress)
        }
    }

    /// `currentStep(for:)` without moving the route: the result is computed
    /// as if the user stood at `location`, and the step index and departure
    /// flag stay as the voice coach left them. An assistant read uses this:
    /// its fix can be a minute old and as coarse as the ambient service's,
    /// and a sticky index moved past a turn by it would never come back, so
    /// that turn's alert would never play.
    func peekStep(for location: CLLocation) -> StepResult? {
        state.withLock { route in
            route.fixProgress(at: location).map { route.stepResult(at: location, progress: $0) }
        }
    }

    // MARK: - Public types

    struct Snapshot {
        let destinationLabel: String
        let destinationLatitude: Double
        let destinationLongitude: Double
        let totalDistanceMeters: Double
        let totalDurationSeconds: TimeInterval
        let stepCount: Int
        let currentStepIndex: Int
        let engagedAt: Date
        /// The steps were built from a route read from Apple Health.
        let builtFromAppleHealthRoute: Bool
    }

    struct StepResult {
        let currentStepIndex: Int
        /// The instruction for the segment the user is currently on.
        /// Often empty for the first auto-generated step ("Proceed to
        /// Maple Ave"); use `upcomingInstruction` for narration.
        let currentInstruction: String
        /// "Turn right onto Oak St" — the next thing the user
        /// must DO. This is what the AI should narrate.
        let upcomingInstruction: String
        let distanceToUpcomingStepMeters: Double
        let remainingDistanceMeters: Double
        let destinationLabel: String
        /// True when the user is within 25 m of the destination.
        let arrived: Bool
    }
}

// MARK: - Step from an MKPolyline

extension ActiveRouteSession.InternalStep {
    /// A step from an `MKPolyline` (an `MKRouteStep`'s geometry): the
    /// polyline's points are copied into `coordinates`.
    init(instructions: String, distance: CLLocationDistance, polyline: MKPolyline) {
        let points = UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount)
        self.init(instructions: instructions, distance: distance, coordinates: points.map(\.coordinate))
    }
}

// MARK: - Route state

/// Everything the session tracks for the engaged route. A value type held in
/// the session's lock; every function here is pure over it.
private struct RouteState: Sendable {
    typealias InternalStep = ActiveRouteSession.InternalStep

    var steps: [InternalStep] = []
    var totalDistance: CLLocationDistance = 0
    var totalDuration: TimeInterval = 0
    var destinationLabel: String = ""
    var destinationCoord: CLLocationCoordinate2D?
    var engagedAt: Date?
    /// The steps were built from a route read from Apple Health.
    var fromAppleHealth = false
    /// Index of the most recently entered step, sticky so we don't
    /// jump backwards through the route when GPS jitter places the
    /// user momentarily closer to an earlier step's path.
    var currentStepIndex: Int = 0
    /// Set once a fix lands more than `departureMeters` from the route's end.
    /// A loop ends where it starts, so until the user has been away from the
    /// end, being near it is the start, not the finish.
    var hasLeftEnd = false
    static let departureMeters: CLLocationDistance = 50

    /// Where the user is along the route: the step index and whether they
    /// have been away from the route's end.
    struct Progress {
        let stepIndex: Int
        let hasLeftEnd: Bool
    }

    func snapshot() -> ActiveRouteSession.Snapshot? {
        guard !steps.isEmpty, let coord = destinationCoord else { return nil }
        return ActiveRouteSession.Snapshot(
            destinationLabel: destinationLabel,
            destinationLatitude: coord.latitude,
            destinationLongitude: coord.longitude,
            totalDistanceMeters: totalDistance,
            totalDurationSeconds: totalDuration,
            stepCount: steps.count,
            currentStepIndex: currentStepIndex,
            engagedAt: engagedAt ?? Date(),
            builtFromAppleHealthRoute: fromAppleHealth
        )
    }

    /// The progress the stored one moves to at `location`: departure noted
    /// first, then the step index advanced. Nil with no route.
    func fixProgress(at location: CLLocation) -> Progress? {
        guard let lastStep = steps.last else { return nil }
        let hasLeftEnd = departed(from: location, lastStep: lastStep)
        return Progress(stepIndex: advancedStepIndex(for: location, hasLeftEnd: hasLeftEnd), hasLeftEnd: hasLeftEnd)
    }

    func stepResult(at location: CLLocation, progress: Progress) -> ActiveRouteSession.StepResult {
        let index = progress.stepIndex
        let upcomingStep = steps[min(index + 1, steps.count - 1)]
        let ahead = distancesAhead(of: location, progress: progress)
        return ActiveRouteSession.StepResult(
            currentStepIndex: index,
            currentInstruction: steps[index].instructions,
            upcomingInstruction: upcomingStep.instructions,
            distanceToUpcomingStepMeters: ahead.toUpcoming,
            remainingDistanceMeters: ahead.remaining,
            destinationLabel: destinationLabel,
            arrived: hasArrived(at: location, progress: progress)
        )
    }

    /// Distance to the next maneuver and to the destination. The next
    /// maneuver is the start of the step after the current one; on the last
    /// step it is the route's end (the destination). Remaining distance is
    /// the straight line to the end of the current step plus every later
    /// step's length. On a last step the user has not yet been away from (a
    /// single-step loop, at its start) the step's full length counts instead,
    /// so its end is not mistaken for the finish.
    private func distancesAhead(of location: CLLocation, progress: Progress) -> (toUpcoming: Double, remaining: Double) {
        let index = progress.stepIndex
        let current = steps[index]
        let isLast = index == steps.count - 1
        let end = isLast ? routeEnd(current) : current.coordinates.last
        let toEnd = end.map { Self.distance(from: location, to: $0) } ?? current.distance
        guard !isLast else { return (toEnd, progress.hasLeftEnd ? toEnd : current.distance) }
        let later = steps.dropFirst(index + 1).reduce(0.0) { $0 + $1.distance }
        let toNext = Self.distanceToStart(from: location, of: steps[index + 1].coordinates)
        return (toNext, toEnd + later)
    }

    /// Within 25 m of the route's end, on its last step, after the user has
    /// been away from the end — so a loop doesn't arrive at its start.
    private func hasArrived(at location: CLLocation, progress: Progress) -> Bool {
        guard progress.hasLeftEnd, progress.stepIndex == steps.count - 1,
              let lastStep = steps.last, let end = routeEnd(lastStep) else { return false }
        return Self.distance(from: location, to: end) <= 25
    }

    /// Whether the user has been away from the route's end, counting a fix
    /// at `location`: once true, it stays true.
    private func departed(from location: CLLocation, lastStep: InternalStep) -> Bool {
        guard !hasLeftEnd, let end = routeEnd(lastStep) else { return hasLeftEnd }
        return Self.distance(from: location, to: end) > Self.departureMeters
    }

    /// Where the route ends: the last point of the last step's path, else
    /// the destination it was built for. Not the centre of the path's
    /// bounding box, which is halfway along a straight final leg.
    private func routeEnd(_ lastStep: InternalStep) -> CLLocationCoordinate2D? {
        lastStep.coordinates.last ?? destinationCoord
    }

    /// Find the closest step path to the user's current position. Steps
    /// are short and ordered, so we walk forward from the current sticky
    /// index — never back. That avoids GPS jitter causing "you're back at
    /// step 1" false positives when the user briefly drifts near an earlier
    /// turn.
    ///
    /// The last step is out of reach until the user has been away from the
    /// route's end (`hasLeftEnd`): on a loop the finish is the start, and
    /// proximity alone would put the user on the last step at the first fix.
    /// Returns the index; the caller decides whether to store it.
    private func advancedStepIndex(for location: CLLocation, hasLeftEnd: Bool) -> Int {
        let lastEnterable = hasLeftEnd ? steps.count - 1 : max(0, steps.count - 2)
        let lookahead = min(lastEnterable, currentStepIndex + 5)
        guard currentStepIndex <= lookahead else { return currentStepIndex }
        let candidates = currentStepIndex ... lookahead
        let nearest = candidates.min { lhs, rhs in
            Self.nearestDistance(from: location, to: steps[lhs].coordinates)
                < Self.nearestDistance(from: location, to: steps[rhs].coordinates)
        }
        return max(nearest ?? currentStepIndex, currentStepIndex)
    }

    private static func distance(from location: CLLocation, to coord: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: coord.latitude, longitude: coord.longitude).distance(from: location)
    }

    /// Distance from a point to a path: the minimum over the path's vertex
    /// coordinates — good enough for foot-pace navigation.
    private static func nearestDistance(from location: CLLocation, to path: [CLLocationCoordinate2D]) -> Double {
        path.map { distance(from: location, to: $0) }.min() ?? .greatestFiniteMagnitude
    }

    /// Distance to a path's FIRST coordinate: "distance to the start of the
    /// upcoming step" — how far until the user needs to turn, not how far the
    /// closest vertex of the next leg is.
    private static func distanceToStart(from location: CLLocation, of path: [CLLocationCoordinate2D]) -> Double {
        path.first.map { distance(from: location, to: $0) } ?? .greatestFiniteMagnitude
    }
}
