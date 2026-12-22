// directions.routeTo, next_step and clear: routing to a destination, the
// hospital safety notice, and turn-by-turn on the engaged route.

import CoreLocation
import Foundation

extension WorkoutLiveCoachingNamespace {
    // ── Directions (route the user back to a meaningful place) ─
    // Not gated on `workoutActive()`: the cloud consent sheet
    // (ProviderConsentSheet) discloses "your position when you ask for
    // directions" and the Get Me Back trail while it runs, which is what
    // directions.routeTo / next_step and location.journey release.
    var directionsRouteToEntry: FactEntry {
        .actionAsync(
            key: "directions.routeTo",
            description: Self.directionsRouteToDescription,
            parameters: [
                ActionParam("destination", Self.directionsRouteToDestinationDescription),
                ActionParam("address", "Required when destination=='address'. Free-text address — Apple's geocoder handles loose phrasings like 'corner of Elm Pkwy and Hill Rd, Springfield'. Ignored for the other destinations.", required: false),
                ActionParam("mode", "Transport mode. 'walking' (default — best for breadcrumb-back / get-me-help scenarios) or 'driving'.", required: false)
            ],
            writes: Self.directionsRouteToWrites
        ) { args in await self.resolveDirectionsRouteTo(args) }
    }

    private static let directionsRouteToDescription = """
    Compute a walking (or driving) route from the user's CURRENT position to a meaningful destination, using MapKit / MKDirections. Use this when the user says 'get me back to where I started' / 'where's the nearest parking' \
    / 'walk me back to the trailhead' / 'hospital nearest me' / 'lead me home'. The breadcrumb origin only exists when the user has engaged Get Me Back mode (see the Fitness tab's 'Get Me Back' card) — if the user hasn't, the 'origin' \
    destination returns notRecorded; route to a typed address or a POI category instead. Returns destination label, lat/lon, total distance in meters, expected travel time in seconds, transport mode, and the first 1–3 turn-by-turn \
    step instructions ready to read aloud. Network-required: MKLocalSearch + MKDirections both call out, so this tool returns notRecorded when offline (the offline compass-arrow back to the breadcrumb origin lives in the Get \
    Me Back screen, not this tool). For destination='address', and for any destination while directions are already engaged, the first call routes nothing \
    and returns status=confirmation_required with an ask_user question: ask it and end your reply; call again with the same arguments only if their next \
    message is a plain yes.
    """

    private static let directionsRouteToDestinationDescription = """
    What to route to. One of: 'origin' (the breadcrumb origin where the user dropped the pin via Get Me Back mode), 'home' (the user's saved home address from Settings — returns notRecorded if unset, hint-the-user to add it), 'parking' \
    (nearest parking lot), 'park' (nearest park), 'help' (nearest hospital, when the user asks to be routed to one), 'police' (nearest police station), 'fire' (nearest fire station), 'address' (forward-geocode \
    the `address` argument). 'start', 'where i started' and 'trailhead' also mean 'origin'; 'hospital', 'medical', 'emergency' and 'er' mean 'help'; \
    'parking lot', 'police station' and 'fire station' mean 'parking', 'police' and 'fire'. \
    Pick 'origin' for 'lead me back' / 'back to the trailhead', 'home' for 'lead me home', 'help' for 'nearest hospital', 'address' when the user names a specific place ('Lakeside Park trailhead'). This is not an emergency \
    service: a hospital result carries `safety_first`, which you say before anything else. If the user says they are hurt, injured or unwell, tell them to call their local emergency number first.
    """

    @MainActor private func resolveDirectionsRouteTo(_ args: [String: String]) async -> FactValue {
        let destinationKey = (args["destination"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()) ?? ""
        guard !destinationKey.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "destination is required (origin / home / parking / park / help / police / fire / address)")
        }
        let mode = routingMode(args)
        let destination: DirectionsService.Destination
        switch destinationResolution(for: destinationKey, args: args) {
        case let .resolved(value): destination = value
        case let .failed(value): return value
        }
        let safetyFirst = medicalSafetyNotice(for: destination)
        if let ask = routeUnconfirmed(destination, typed: destinationKey == "address") { return Self.withSafetyNotice(ask, safetyFirst) }
        guard let userLoc = await routingUserLocation() else {
            let noFix = Self.noRoutingFixValue(status: LocationFinder.locationAuthorizationStatus())
            return Self.withSafetyNotice(noFix, safetyFirst)
        }
        let outcome = routeOutcome(await computeRoute(from: userLoc, to: destination, mode: mode), destination: destination)
        return Self.withSafetyNotice(outcome, safetyFirst)
    }

    /// The POI query every medical destination key maps to.
    private static let medicalPOIQuery = "hospital"

    /// A hospital route is a way to reach care, never an emergency service.
    /// For a medical destination the result tells the model to send the user
    /// to the local emergency number first, with the same numbers the Get Me
    /// Back SOS button shows. Nil for every other destination.
    @MainActor func medicalSafetyNotice(for destination: DirectionsService.Destination) -> String? {
        guard case let .poi(query) = destination, query == Self.medicalPOIQuery else { return nil }
        return """
        Say this first, before any route detail, in the user's language: if they are injured, unwell or in danger, call the local emergency number \
        (\(emergencyNumbersHere())) now instead of walking or driving to a hospital. This route is only for reaching care on their own \
        when it is not an emergency. Do not assess the injury or symptoms.
        """
    }

    /// The numbers the Get Me Back SOS button would show right now: the
    /// country the user is in when the last reverse geocode vouches for it,
    /// otherwise the handset-wide fallback.
    @MainActor private func emergencyNumbersHere() -> String {
        let location = services
        let country = EmergencyNumberPolicy.countryCode(
            of: location.roadGeocodingService.current,
            at: location.ambientLocationService.cachedLocation(maxAgeSec: 300)
        )
        return EmergencyNumberPolicy.emergencyNumbersShown(dialling: EmergencyNumberPolicy.emergencyNumber(currentCountry: country))
    }

    /// Adds `safety_first` to a route record, or puts the notice ahead of the
    /// detail of a failed lookup, so the instruction reaches the model either way.
    static func withSafetyNotice(_ value: FactValue, _ notice: String?) -> FactValue {
        guard let notice else { return value }
        switch value {
        case var .record(fields):
            fields["safety_first"] = .string(notice)
            return .record(fields)
        case let .missing(reason, detail):
            return .missing(reason: reason, detail: [notice, detail].compactMap { $0 }.joined(separator: " "))
        default:
            return value
        }
    }

    private func routeOutcome(
        _ result: Result<DirectionsService.RouteResult, Error>?,
        destination: DirectionsService.Destination
    ) -> FactValue {
        switch result {
        case let .success(route)?:
            return .record(routeRecord(route))
        case let .failure(error)?:
            if case DirectionsError.trailNotReadableYet = error {
                return .missing(reason: .unreadable, detail: ActiveTrailRead.unlockToContinueDetail)
            }
            return .missing(reason: .notRecorded, detail: routeFailureDetail(error, destination: destination))
        case nil:
            return .missing(reason: .notRecorded, detail: "route lookup timed out — check connectivity and try again")
        }
    }

    private func routingMode(_ args: [String: String]) -> DirectionsService.Mode {
        let modeRaw = (args["mode"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()) ?? "walking"
        return (modeRaw == "driving") ? .driving : .walking
    }

    private enum DestinationResolution {
        case resolved(DirectionsService.Destination)
        case failed(FactValue)
    }

    // Map the AI-friendly key onto a concrete destination.
    private func destinationResolution(
        for destinationKey: String,
        args: [String: String]
    ) -> DestinationResolution {
        switch Self.routeToPlaces[destinationKey] {
        case .origin?: return .resolved(.origin)
        case .home?: return homeDestination()
        case .address?: return addressDestination(args)
        case let .nearest(query)?: return .resolved(.poi(query: query))
        case nil:
            let keys = Self.routeToPlaces.keys.sorted().joined(separator: ", ")
            return .failed(.missing(reason: .invalidParameter, detail: "unknown destination '\(destinationKey)'. Use one of: \(keys)."))
        }
    }

    /// A place `directions.routeTo` routes to: the Get Me Back pin, the home
    /// address saved in Settings, the `address` argument geocoded, or the
    /// nearest place of a kind, by its MapKit search query.
    enum RouteToPlace: Equatable, Sendable {
        case origin, home, address
        case nearest(String)
    }

    /// Every destination key `directions.routeTo` takes, synonyms included,
    /// with the place each names: the one list the resolver and the write
    /// policy (`directionsRouteToWrites`) both read, so a key the resolver
    /// knows is never refused as an undeclared operation.
    static let routeToPlaces: [String: RouteToPlace] = [
        "origin": .origin, "start": .origin, "where i started": .origin, "trailhead": .origin,
        "home": .home, "address": .address,
        "parking": .nearest("parking lot"), "parking lot": .nearest("parking lot"), "park": .nearest("park"),
        "help": .nearest(medicalPOIQuery), "hospital": .nearest(medicalPOIQuery), "medical": .nearest(medicalPOIQuery),
        "emergency": .nearest(medicalPOIQuery), "er": .nearest(medicalPOIQuery),
        "police": .nearest("police station"), "police station": .nearest("police station"),
        "fire": .nearest("fire station"), "fire station": .nearest("fire station")
    ]

    /// A typed address engages turn-by-turn guidance to it, so the user
    /// confirms it first (`routeUnconfirmed`): an address the model took from
    /// what it read (a web page, a pasted email) would otherwise lead them
    /// somewhere they never asked to go. Home, the start point and the
    /// nearby-place kinds are the app's own places and are asked about only
    /// while directions are engaged.
    private func addressDestination(_ args: [String: String]) -> DestinationResolution {
        let addr = FactTextArgument.singleLine(args["address"])
        guard !addr.isEmpty else {
            return .failed(.missing(reason: .invalidParameter, detail: "address is required when destination=='address'"))
        }
        if let tooLong = Self.addressTooLong(addr) { return .failed(tooLong) }
        return .resolved(.address(addr))
    }

    // "Lead me home". Forward-geocodes the
    // user's saved home address (Settings → Biometrics
    // → Home Address). When unset, returns
    // notRecorded with a clear hint so the AI can tell
    // the user to set it.
    private func homeDestination() -> DestinationResolution {
        let saved = (services.settings.homeAddress ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saved.isEmpty else {
            return .failed(.missing(reason: .notRecorded, detail: "no home address saved — tell the user to set it in Settings → Biometrics → Home Address, then ask again"))
        }
        return .resolved(.address(saved))
    }

    // Compute the route with a 4 s budget: well under the ~10 s main-thread
    // watchdog, and enough for a typical walking-route compute plus
    // geocoding. A suspending timeout race, so the MainActor is never parked
    // while MapKit works. Nil means the budget ran out; a thrown error is
    // kept so the caller can say what actually failed. The lookup runs in
    // its own task, cancelled when the budget runs out, so a route the
    // model was told timed out is not engaged later.
    @MainActor private func computeRoute(
        from userLoc: CLLocation,
        to destination: DirectionsService.Destination,
        mode: DirectionsService.Mode
    ) async -> Result<DirectionsService.RouteResult, Error>? {
        let origin = userLoc.coordinate
        let routing = DirectionsService.Services(
            activeRouteSession: services.activeRouteSession,
            breadcrumbStore: services.breadcrumbStore,
            roadGeocodingService: services.roadGeocodingService
        )
        let lookup = Task.detached { () -> Result<DirectionsService.RouteResult, Error> in
            do {
                return .success(try await DirectionsService.resolveRoute(
                    from: origin, to: destination, mode: mode, services: routing
                ))
            } catch {
                return .failure(error)
            }
        }
        let outcome = await FactResolveTimeout.withTimeout(.directions) { await lookup.value }
        if outcome == nil { lookup.cancel() }
        return outcome
    }

    /// Only a missing breadcrumb origin asks the user to engage Get Me Back;
    /// an offline or no-route failure while a trail is active says so instead.
    private func routeFailureDetail(_ error: Error, destination: DirectionsService.Destination) -> String {
        if case DirectionsError.noBreadcrumbOrigin = error {
            return "no breadcrumb origin set — engage Get Me Back mode first"
        }
        return routeUnavailableDetail(for: destination)
    }

    private func routeUnavailableDetail(for destination: DirectionsService.Destination) -> String {
        return switch destination {
        case .origin:
            "couldn't route back to the starting point — routing service unavailable or no walkable route; check connectivity"
        case let .poi(q):
            "couldn't find a nearby \(q) — try a different query or check connectivity"
        case let .address(text):
            "couldn't route to '\(text)' — geocoder or routing service unavailable"
        }
    }

    private func routeRecord(_ route: DirectionsService.RouteResult) -> [String: FactValue] {
        [
            "destination_label": .string(route.destinationLabel),
            "destination_lat": .double(route.destinationLatitude),
            "destination_lon": .double(route.destinationLongitude),
            "distance_meters": .double(route.distanceMeters),
            "duration_seconds": .double(route.durationSeconds),
            "mode": .string(route.mode),
            "first_steps": .list(route.steps.map { .string($0) }),
            "session_engaged": .boolean(true)
        ]
    }

    // Continuous turn-by-turn. After
    // `directions.routeTo` engages a session, this tool
    // answers "what's my next turn / how far / am I there
    // yet" against the user's live position. Reads from
    // `ActiveRouteSession` (in-memory; offline once engaged)
    // and the cached current location. NO new network round-
    // trips — fast (<10 ms typical).
    var directionsNextStepEntry: FactEntry {
        .fixed(
            key: "directions.next_step",
            description: """
            Live next-turn info for the currently-engaged route from `directions.routeTo`. Returns the upcoming instruction (e.g. 'Turn right onto Oak St'), distance to that turn in meters, total remaining route distance, and \
            an `arrived` boolean that flips true when the user is within 25 m of the destination. Use this on EVERY turn that asks 'what's next' / 'how far now' / 'did I miss the turn' / 'am I there yet' during navigation. Returns notRecorded \
            when no route is engaged — call `directions.routeTo` first or tell the user there's no active route. Computed against the cached location (kept fresh by the workout / ambient location pipeline), so no GPS round-trip.
            """,
            valueType: "Record"
        ) { self.resolveDirectionsNextStep() }
    }

    private func resolveDirectionsNextStep() -> FactValue {
        guard let session = services.activeRouteSession.snapshot() else {
            return .missing(reason: .notRecorded, detail: "no active route — call directions.routeTo to engage one first")
        }
        guard !services.engagedRouteWithheld else { return AppleHealthWithheld.answer("The route being followed") }
        guard let currentLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(reason: .notRecorded, detail: "the phone has no current location for the user — opening the app or starting a workout lets it find one")
        }
        guard let step = services.activeRouteSession.peekStep(for: currentLoc) else {
            return .missing(reason: .notRecorded, detail: "route engaged but step lookup returned nothing — try directions.routeTo again")
        }
        return .record(nextStepRecord(session: session, step: step))
    }

    private func nextStepRecord(
        session: ActiveRouteSession.Snapshot,
        step: ActiveRouteSession.StepResult
    ) -> [String: FactValue] {
        [
            "destination_label": .string(step.destinationLabel),
            "current_step_index": .integer(step.currentStepIndex),
            "step_count": .integer(session.stepCount),
            "current_instruction": .string(step.currentInstruction),
            "upcoming_instruction": .string(step.upcomingInstruction),
            "distance_to_upcoming_step_meters": .double(step.distanceToUpcomingStepMeters),
            "remaining_distance_meters": .double(step.remainingDistanceMeters),
            "arrived": .boolean(step.arrived)
        ]
    }

    // Clear / dismiss the active route session. Use when the
    // user says "never mind", "I'm not going there anymore",
    // or has clearly arrived (the AI can decide based on the
    // `arrived` flag from `directions.next_step`).
    var directionsClearEntry: FactEntry {
        .action(
            key: "directions.clear",
            description: """
            [ACTION] Clear the currently-engaged route from `directions.routeTo`. Call this when the user says 'never mind' / 'cancel that' / 'I'm not going there' / 'forget it' OR when `directions.next_step` returned `arrived=true` \
            and the user has acknowledged arrival. The first call clears nothing and returns status=confirmation_required with an ask_user question: ask it and end your reply; \
            call again only if their next message is a plain yes. After clearing, `directions.next_step` returns notRecorded. Safe to call when nothing is engaged.
            """,
            parameters: [],
            writes: .confirmed
        ) { _ in clearDirections() }
    }
}
