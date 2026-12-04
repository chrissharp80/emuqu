import CoreLocation
import Foundation

// The navigation half of `WorkoutLiveCoachingNamespace`. The workout's
// reverse-geocoded location and the location.current / location.situation
// actions are in `LiveCoachingFacts.swift`; the journey,
// roads-ahead, directions, thresholds, interval and HRR facts live here.
//
// Anything these entries call in the other file is internal rather than
// `private`, because Swift's `private` does not reach across files.

extension WorkoutLiveCoachingNamespace {
    /// Journey, route topology and roads-ahead facts.
    var navigationEntries: [FactEntry] {
        [
            journeyEntry,
            locationRoadsAheadEntry,
            locationCurrentDetailedEntry,
            locationSetAddressEntry,
            directionsRouteToEntry,
            directionsNextStepEntry,
            directionsClearEntry,
            workoutLiveThresholdsActiveEntry,
            workoutLiveThresholdsAnyBreachingEntry,
            workoutLiveThresholdsBreachStateEntry,
            workoutLiveIntervalActiveEntry,
            workoutLiveIntervalCurrentStepEntry,
            workoutLiveIntervalNextStepEntry,
            workoutLiveHrrCaptureStatusEntry
        ]
    }

    // `location.roads_ahead`: forward-looking
    // road network awareness ("you're approaching Birch Lane
    // in 200 ft") WITHOUT a destination route engaged.
    // Built on RoadAwarenessEngine over the OSM road graph
    // fetched + cached by RoadGraphService. Pure tile-cached
    // after the first call into a cell — no per-query latency
    // for repeated lookups within a 250 m radius. Returns a
    // structured event list AND a pre-built spoken phrase
    // the AI can read verbatim.
    private var locationRoadsAheadEntry: FactEntry {
        .actionAsync(
            key: "location.roads_ahead",
            description: """
            [ACTION] Forward-looking road awareness — what's on the road AHEAD of the user, NOT behind them. Returns: current_road (snapped from OSM, may differ from `location.current.road` in newly-mapped areas), confidence (0–1, low \
            values mean don't quote a road name), road_continues_for_meters (distance until the current road ends or the name changes), events (ordered list of upcoming intersections with cross_streets + distance_meters + is_roundabout, OR a \
            final road_ends event with continuations). Each event includes a `kind` field ('intersection' or 'road_ends') and `distance_meters`. Also returns a pre-built `phrase` ('on Willow Grove, approaching Maple Ave in 220 \
            ft') the AI can speak verbatim — but ONLY when the engine could safely construct one. When no road could be matched, the result is neighborhood_only = true with confidence 0, no current_road and no events, and a \
            phrase like 'walking through Shimokitazawa' that is safe to say; never add a road name to it. Otherwise a low-confidence match returns notRecorded: do NOT invent a road name; say 'I don't have road data for this stretch' \
            instead. Works globally where OSM has road coverage; degrades gracefully in unnamed-street regions (Japan, Korea, parts of Latin America) by falling back to that neighborhood phrasing. PRIVACY: precise location is only released during \
            an active workout — when none is running this returns notRecorded.
            """,
            parameters: [],
            writes: .readOnly
        ) { _ in await self.resolveLocationRoadsAhead() }
    }

    @MainActor private func resolveLocationRoadsAhead() async -> FactValue {
        // Privacy: gate precise location on
        // an active workout (roads_ahead returns the user's
        // snapped road + lat/lon-derived geometry).
        guard self.workoutActive() else { return self.locationGatedOffMessage() }
        guard let cachedLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(reason: .notRecorded, detail: "no fresh GPS fix — open the app foreground or start a workout")
        }
        let neighborhoodFallback = services.ambientLocationService.cachedResolvedAddress(maxAgeSec: 300)?.subdivision
        guard let result = await roadAwareness(at: cachedLoc, neighborhoodFallback: neighborhoodFallback) else {
            return noRoadGraphMissing
        }
        guard roadsAheadIsSafeToQuote(result) || Self.isNeighborhoodOnly(result) else { return lowConfidenceMissing }
        return .record(roadsAheadRecord(result))
    }

    private var noRoadGraphMissing: FactValue {
        .missing(
            reason: .notRecorded,
            detail: "no road graph available for this area — OSM may not have coverage, or the tile fetch timed out"
        )
    }

    // Enforce the safety contract IN CODE, not just via
    // prompt: a model can quote tentative results despite
    // the prompt rule, and a fabricated road can prompt a
    // turn the user never needed. When confidence
    // is below the safety threshold OR the engine
    // couldn't construct a phrase, return .missing so
    // the model literally can't quote a road name —
    // there's nothing to quote.
    private func roadsAheadIsSafeToQuote(_ result: RoadAwarenessEngine.AwarenessResult) -> Bool {
        result.confidence >= 0.4 && result.phrase != nil
    }

    /// Nothing snapped, so the engine fell back to the neighbourhood: a
    /// phrase with no road name and no events, which is safe to say even at
    /// zero confidence because it claims no road.
    private static func isNeighborhoodOnly(_ result: RoadAwarenessEngine.AwarenessResult) -> Bool {
        result.currentRoadName == nil && result.events.isEmpty && result.phrase != nil
    }

    // The confidence blends the snap distance (0 at the 40 m snap limit)
    // with bearing trust, so 0.4 is reached within about 34 m of a road
    // with a trusted heading and about 26 m without one.
    private var lowConfidenceMissing: FactValue {
        .missing(
            reason: .notRecorded,
            detail: "road awareness confidence too low for this fix (more than ~26 m from the nearest road without a trusted heading, ~34 m with one, or no nameable road here) — say 'I don't have road data for this stretch'"
        )
    }

    // The engine is async (tile fetch).
    // Capped at 3 s. iOS App Watchdog
    // kills the app at ~10 s of unresponsive main,
    // and blocking like this adds up across calls.
    // When we time out, we return nil and the caller
    // (the AI) degrades gracefully ("road data not
    // available right now"). The Overpass fetch
    // continues in the background and warms the cache
    // for the next call.
    // Implemented as a suspending timeout race (no
    // semaphore bridge). FactResolveTimeout deliberately
    // does NOT cancel the loser, so the background
    // cache-warm contract above still holds.
    @MainActor private func roadAwareness(
        at location: CLLocation,
        neighborhoodFallback: String?
    ) async -> RoadAwarenessEngine.AwarenessResult? {
        await FactResolveTimeout.withTimeout(seconds: 3) {
            await RoadAwarenessEngine.awareness(
                for: location,
                neighborhoodFallback: neighborhoodFallback,
                roadGraph: services.roadGraphService
            )
        }
    }

    private func roadsAheadRecord(_ result: RoadAwarenessEngine.AwarenessResult) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "confidence": .double(result.confidence),
            "neighborhood_only": .boolean(Self.isNeighborhoodOnly(result))
        ]
        if let name = result.currentRoadName {
            rec["current_road"] = .string(name)
        }
        if let cont = result.roadContinuesForMeters {
            rec["road_continues_for_meters"] = .double(cont)
        }
        if let phrase = result.phrase {
            rec["phrase"] = .string(phrase)
        }
        rec["events"] = .list(result.events.map { roadEventRecord($0) })
        return rec
    }

    private func roadEventRecord(_ event: RoadAwarenessEngine.LookaheadEvent) -> FactValue {
        var er: [String: FactValue] = [
            "distance_meters": .double(event.distanceMeters)
        ]
        switch event.kind {
        case let .intersection(crossStreets, isRoundabout):
            er["kind"] = .string("intersection")
            er["cross_streets"] = .list(crossStreets.map { .string($0) })
            er["is_roundabout"] = .boolean(isRoundabout)
        case let .roadEnds(continuations):
            er["kind"] = .string("road_ends")
            er["continuations"] = .list(continuations.map { .string($0) })
        }
        return .record(er)
    }

    private var locationCurrentDetailedEntry: FactEntry {
        .action(
            key: "location.current_detailed",
            description: """
            [ACTION] Get the user's current location with FULL navigation detail in ONE call: precise coords, heading (course over ground in degrees, 0=N/90=E + heading_compass cardinal), speed (m/s, mph, km/h), altitude (m + ft), GPS \
            horizontal_accuracy_m, plus the full reverse-geocoded address bundle (road / locality / sub_locality / administrative_area / sub_administrative_area \
            / country / country_code / postal_code / time_zone / area_of_interest / nearest_cross_street / nearest_intersection / compact_address / apple_maps_url / google_maps_url / lat_lon_string). Use for directional / precision \
            questions: 'which way am I facing', 'am I going up or down', 'how fast am I moving', 'what's the zip code here', 'am I in a different time zone'. Heading and speed are nil when stationary. When the address cache is older \
            than 5 min the coordinates, heading, speed and altitude are still returned, the address fields are left out and address_status is 'pending'. PRIVACY: precise location is only \
            released during an active workout — when none is running this returns notRecorded (location is workout-only; don't guess coordinates). For 'what's around me' / 'turn right in 200 ft' use the directions namespace.
            """,
            parameters: [],
            writes: .readOnly
        ) { _ in self.resolveLocationCurrentDetailed() }
    }

    private func resolveLocationCurrentDetailed() -> FactValue {
        // Privacy: gate precise location on
        // an active workout. This action returns the FULL nav
        // envelope (3-5 m coords + heading + speed + altitude),
        // so it must honor the same workout gate.
        guard self.workoutActive() else { return self.locationGatedOffMessage() }
        // Cache-only read. The app populates AmbientLocationService
        // on foreground; the AI doesn't need to know anything about
        // permissions, GPS pipelines, or timeouts. The address cache is
        // refreshed by distance and rate limit, not by time, so a fresh
        // fix is still returned when the address is older than 300 s.
        guard let cachedLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(
                reason: .notRecorded,
                detail: "location cache not warm yet — ask the user to open Emuqu for a moment, then ask again"
            )
        }
        let cachedRoad = services.ambientLocationService.cachedResolvedAddress(maxAgeSec: 300)
        return .record(detailedLocationRecord(cachedLoc, road: cachedRoad))
    }

    private func detailedLocationRecord(
        _ cachedLoc: CLLocation,
        road cachedRoad: RoadGeocodingService.RoadContext?
    ) -> [String: FactValue] {
        let lat = cachedLoc.coordinate.latitude
        let lon = cachedLoc.coordinate.longitude
        var rec = addressFields(lat: lat, lon: lon, cachedLoc: cachedLoc, cachedRoad: cachedRoad)
        addMotionFields(&rec, from: cachedLoc)
        return rec
    }

    private func addressFields(
        lat: Double,
        lon: Double,
        cachedLoc: CLLocation,
        cachedRoad: RoadGeocodingService.RoadContext?
    ) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "status": .string("resolved"),
            "address_status": .string(cachedRoad == nil ? "pending" : "resolved"),
            "lat": .double(lat),
            "lon": .double(lon),
            "horizontal_accuracy_m": .double(cachedLoc.horizontalAccuracy)
        ]
        if let cachedRoad {
            rec.merge(geocodedFields(cachedRoad)) { _, new in new }
        }
        rec.merge(mapLinkFields(lat: lat, lon: lon, cachedLoc: cachedLoc)) { _, new in new }
        return rec
    }

    private func geocodedFields(_ cachedRoad: RoadGeocodingService.RoadContext) -> [String: FactValue] {
        let rec: [String: FactValue] = [
            "road": .from(cachedRoad.road),
            "locality": .from(cachedRoad.locality),
            "administrative_area": .from(cachedRoad.administrativeArea),
            "country": .from(cachedRoad.country),
            "country_code": .from(cachedRoad.countryCode),
            "compact_address": .string(cachedRoad.compactAddress),
            "nearest_cross_street": .from(cachedRoad.nearestCrossStreet),
            "nearest_intersection": .from(cachedRoad.nearestIntersection),
            "sub_locality": .from(cachedRoad.subLocality),
            "sub_administrative_area": .from(cachedRoad.subAdministrativeArea),
            "postal_code": .from(cachedRoad.postalCode),
            "time_zone": .from(cachedRoad.timeZoneIdentifier),
            "area_of_interest": .from(cachedRoad.areaOfInterest)
        ]
        return rec
    }

    private func mapLinkFields(lat: Double, lon: Double, cachedLoc: CLLocation) -> [String: FactValue] {
        [
            "apple_maps_url": .string("https://maps.apple.com/?ll=\(lat),\(lon)"),
            "google_maps_url": .string("https://www.google.com/maps/search/?api=1&query=\(lat),\(lon)"),
            "lat_lon_string": .string(String(format: "%.5f,%.5f", lat, lon)),
            "age_seconds": .double(Date().timeIntervalSince(cachedLoc.timestamp)),
            "source": .string("cached")
        ]
    }

    private func addMotionFields(_ rec: inout [String: FactValue], from cachedLoc: CLLocation) {
        if cachedLoc.verticalAccuracy >= 0 {
            rec["altitude_m"] = .double(cachedLoc.altitude)
            rec["altitude_ft"] = .double(cachedLoc.altitude * UnitConstants.feetPerMeter)
        }
        if cachedLoc.course >= 0 {
            rec["heading_degrees"] = .double(cachedLoc.course)
            rec["heading_compass"] = .string(Self.compassDirection(degrees: cachedLoc.course))
        }
        if cachedLoc.speed >= 0 {
            rec["speed_mps"] = .double(cachedLoc.speed)
            rec["speed_mph"] = .double(cachedLoc.speed * UnitConstants.mphPerMetersPerSecond)
            rec["speed_kmh"] = .double(cachedLoc.speed * 3.6)
        }
    }

    // ── Forward geocoding (AI-driven location override) ───────
    private var locationSetAddressEntry: FactEntry {
        .actionAsync(
            key: "location.set_address",
            description: """
            [ACTION] Forward-geocode a free-text address the user TOLD you (e.g. 'I'm at the corner of Elm and 5th in Springfield', 'I'm at Lakeside Park entrance'). Apple's geocoder resolves loose natural-language queries — most corner-of \
            / landmark / address phrasings work. On success, the resolved road / city / state / country override the ambient road context so all subsequent live-location reads (and your own next-turn answers) reflect what the user said. \
            Use this when `workout.live.location.road` returns missing or stale and the user provides a verbal location. Returns the resolved address record on success; returns invalidParameter when the geocoder \
            can't match or can't be reached, and notRecorded when it doesn't answer in time (retry, don't ask the user to rephrase). The first call \
            changes nothing and returns status=confirmation_required with an ask_user question: ask it and end your reply; call again with the same address only if their next message is a plain yes.
            """,
            parameters: [
                ActionParam("address", "The free-text address the user gave. Examples: 'corner of Elm Pkwy and Hill Rd, Springfield', 'Lakeside Park trailhead', '1600 Pennsylvania Ave Washington DC'. Pass it verbatim — Apple's geocoder handles the parsing.")
            ],
            writes: .confirmed
        ) { args in await self.resolveLocationSetAddress(args) }
    }

    @MainActor private func resolveLocationSetAddress(_ args: [String: String]) async -> FactValue {
        let query = FactTextArgument.singleLine(args["address"])
        guard !query.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "address is required")
        }
        if let unconfirmed = addressUnconfirmed(query) { return unconfirmed }
        switch await geocodedRoadContext(query) {
        case let .matched(context)?:
            // Apply the override on MainActor so the published
            // `current` propagates correctly.
            services.roadGeocodingService.overrideContext(context)
            return .record(roadContextRecord(context))
        case .unmatched?:
            return .missing(reason: .invalidParameter, detail: "geocoder couldn't match '\(query)' or couldn't be reached — if it already names a street and city, try again shortly; otherwise ask for a more specific address (street + city)")
        case nil:
            return .missing(reason: .notRecorded, detail: "the geocoder didn't answer in time (slow network or rate limit) — the address may be fine; try again in a moment rather than asking the user to rephrase it")
        }
    }

    /// The answer asking the user first, else nil once they confirmed this
    /// address. An address the model took from what it read (a web page, a
    /// route or road name) would move every later location answer.
    @MainActor private func addressUnconfirmed(_ query: String) -> FactValue? {
        Self.unconfirmedAddress(
            query, action: "location.set_address", question: Self.setAddressQuestion(query),
            context: .live(services)
        )
    }

    /// The longest free-text address the assistant may act on. It is shown
    /// whole in the app's question, and an address is a line, not a page.
    static let maxAddressLength = 200

    /// Why the assistant may not act on a free-text address the model
    /// supplied yet: it is too long, or the user has not confirmed it under
    /// the app's question. Nil once they have.
    @MainActor
    static func unconfirmedAddress(
        _ address: String, action: String, question: String, context: AssistantMemoryNamespace.DestructiveActionContext
    ) -> FactValue? {
        if let tooLong = addressTooLong(address) { return tooLong }
        return context.gate(action: action, target: address, question: question)
    }

    /// The refusal for an address longer than `maxAddressLength`, else nil.
    static func addressTooLong(_ address: String) -> FactValue? {
        guard address.count > maxAddressLength else { return nil }
        return .missing(
            reason: .invalidParameter,
            detail: "the address is \(address.count) characters; keep it to \(maxAddressLength) or fewer and call again"
        )
    }

    static func setAddressQuestion(_ address: String) -> String {
        String(localized: "Set your location to “\(address)”?", bundle: LanguageManager.appBundle)
    }

    static func routeToAddressQuestion(_ address: String) -> String {
        String(localized: "Get directions to “\(address)”?", bundle: LanguageManager.appBundle)
    }

    /// What a forward geocode came back with; nil from the timeout race
    /// means it did not come back in time.
    private enum AddressLookup: Sendable {
        case matched(RoadGeocodingService.RoadContext)
        case unmatched
    }

    // Forward-geocode is async; suspend on it directly.
    // Suspending timeout race (no semaphore bridge), so the MainActor is
    // never parked. 12 s budget: the queued forward geocode can wait for an
    // in-flight geocoder call (≤5 s, its own timeout), then the 1 s rate
    // floor (no failure backoff for forward geocodes), then make its own
    // ≤5 s call, so a shorter cap would report a slow but valid address as
    // unmatched. A timeout is kept
    // apart from a no-match so the model doesn't ask the user to rephrase
    // an address that was never checked.
    @MainActor private func geocodedRoadContext(_ query: String) async -> AddressLookup? {
        let geocoding = services.roadGeocodingService
        return await FactResolveTimeout.withTimeout(seconds: 12) {
            if let context = await geocoding.geocodeAddress(query) {
                return AddressLookup.matched(context)
            }
            return AddressLookup.unmatched
        }
    }

    private func roadContextRecord(_ context: RoadGeocodingService.RoadContext) -> [String: FactValue] {
        [
            "status": .string("resolved"),
            "road": .from(context.road),
            "locality": .from(context.locality),
            "administrative_area": .from(context.administrativeArea),
            "country": .from(context.country),
            "country_code": .from(context.countryCode),
            "compact_address": .string(context.compactAddress),
            "lat": .double(context.observedAtCoord.latitude),
            "lon": .double(context.observedAtCoord.longitude)
        ]
    }

    // ── Directions (route the user back to a meaningful place) ─
    // Not gated on `workoutActive()`: the cloud consent sheet
    // (ProviderConsentSheet) discloses "your position when you ask for
    // directions" and the Get Me Back trail while it runs, which is what
    // directions.routeTo / next_step and location.journey release.
    private var directionsRouteToEntry: FactEntry {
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
            let noFix = FactValue.missing(reason: .notRecorded, detail: "couldn't get a current location fix to route from — open the app foreground or start a workout to warm up the GPS pipeline")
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
        let country = GetMeBackView.countryCode(
            of: location.roadGeocodingService.current,
            at: location.ambientLocationService.cachedLocation(maxAgeSec: 300)
        )
        return GetMeBackView.emergencyNumbersShown(dialling: GetMeBackView.emergencyNumber(currentCountry: country))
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
        let saved = (services.settingsManager.settingsSnapshot.homeAddress ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saved.isEmpty else {
            return .failed(.missing(reason: .notRecorded, detail: "no home address saved — tell the user to set it in Settings → Biometrics → Home Address, then ask again"))
        }
        return .resolved(.address(saved))
    }

    // Fast-path the cache. Workout running
    // with phone locked = AmbientLocationService /
    // WorkoutLocationManager have been keeping fresh fixes
    // in `services.roadGeocodingService.current` and
    // `services.ambientLocationService.latestLocation`. No
    // reason to cold-fetch.
    @MainActor private func routingUserLocation() async -> CLLocation? {
        if let cached = services.ambientLocationService.cachedLocation(maxAgeSec: 60) {
            return cached
        }
        return await coldGPSFix()
    }

    // Cold-GPS fix as a suspending timeout race (no
    // semaphore bridge). Budgets:
    // 7 s outer ceiling around LocationFinder's own 5 s
    // fix timeout; failure or timeout falls into the
    // same "couldn't get a fix" envelope. Fix only: routing
    // needs no address, so no reverse geocode is spent here.
    @MainActor private func coldGPSFix() async -> CLLocation? {
        await FactResolveTimeout.withTimeout(seconds: 7) {
            do {
                return try await LocationFinder.detachedFirstUsableLocation(timeoutSec: 5)
            } catch {
                debugLog("[directions.routeTo] cold GPS fix failed: \(error.localizedDescription)")
                return nil
            }
        }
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
        let outcome = await FactResolveTimeout.withTimeout(seconds: 4) { await lookup.value }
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
    private var directionsNextStepEntry: FactEntry {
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
        guard let currentLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(reason: .notRecorded, detail: "no current location fix — open the app foreground or start a workout to warm up the GPS pipeline")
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
    private var directionsClearEntry: FactEntry {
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

    // ── Thresholds (user-declared physiological constraints) ──
    private var workoutLiveThresholdsActiveEntry: FactEntry {
        .fixed(
            key: "workout.live.thresholds.active",
            description: "List of physiological thresholds the user pre-set for THIS workout (e.g. 'HR > 135 for 30s', 'stay above zone 2 power'). Empty when the user chose silent mode. Returned only while a workout is recording.",
            valueType: "List"
        ) { self.resolveActiveThresholds() }
    }

    private func resolveActiveThresholds() -> FactValue {
        guard let s = self.snapshot() else {
            return .missing(reason: .notRecorded, detail: "no workout active")
        }
        // An empty list (no thresholds set, or silent mode) is the answer,
        // not missing data.
        return .list(s.activeThresholds.map { activeThresholdRecord($0) })
    }

    private func activeThresholdRecord(_ t: AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot) -> FactValue {
        .record([
            "id": .string(t.id),
            "metric": .string(t.metric),
            "condition": .string(t.condition),
            "value": .double(t.value),
            "debounce_sec": .integer(t.debounceSec),
            "cooldown_sec": .integer(t.cooldownSec),
            "user_cue": .from(t.userCue)
        ])
    }

    private var workoutLiveThresholdsAnyBreachingEntry: FactEntry {
        .fixed(
            key: "workout.live.thresholds.any_breaching",
            description: "Whether any user-declared threshold is currently breached past its debounce. Cheap; useful as a guard before fetching the per-threshold breach detail.",
            valueType: "Bool"
        ) {
            guard let s = self.snapshot() else {
                return .missing(reason: .notRecorded, detail: "no workout active")
            }
            let breaching = s.activeThresholds.contains { t in
                Self.isPastDebounce(secs: s.thresholdBreachSec[t.id] ?? 0, debounceSec: t.debounceSec)
            }
            return .boolean(breaching)
        }
    }

    private var workoutLiveThresholdsBreachStateEntry: FactEntry {
        .fixed(
            key: "workout.live.thresholds.breach_state",
            description: "Per-threshold breach progress: for each active threshold, how many CONSECUTIVE seconds the metric has been outside the band. 0 means safely inside. When the value crosses the threshold's debounce_sec the coach fires.",
            valueType: "List"
        ) { self.resolveThresholdBreachState() }
    }

    private func resolveThresholdBreachState() -> FactValue {
        guard let s = self.snapshot() else {
            return .missing(reason: .notRecorded, detail: "no workout active")
        }
        if s.activeThresholds.isEmpty {
            return .missing(reason: .notRecorded, detail: "no thresholds set for this workout")
        }
        return .list(s.activeThresholds.map { breachStateRecord($0, secs: s.thresholdBreachSec[$0.id] ?? 0) })
    }

    private func breachStateRecord(_ t: AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot, secs: Int) -> FactValue {
        .record([
            "id": .string(t.id),
            "metric": .string(t.metric),
            "breach_seconds": .integer(secs),
            "debounce_seconds": .integer(t.debounceSec),
            "is_breaching_past_debounce": .boolean(Self.isPastDebounce(secs: secs, debounceSec: t.debounceSec))
        ])
    }

    /// A threshold is breaching only once it has actually been outside its
    /// band. `secs > 0` matters for milestones, built with a 0 s debounce:
    /// without it, 0 >= 0 marks "tell me at 5 km" as breached from the start.
    private static func isPastDebounce(secs: Int, debounceSec: Int) -> Bool {
        secs > 0 && secs >= debounceSec
    }

    // ── Interval plan progress ────────────────────────────────
    private var workoutLiveIntervalActiveEntry: FactEntry {
        .fixed(
            key: "workout.live.interval.active",
            description: "Whether a structured interval plan is currently bound to this workout. False when the user chose free-form, or when the plan finished.",
            valueType: "Bool"
        ) {
            guard let s = self.snapshot() else {
                return .missing(reason: .notRecorded, detail: "no workout active")
            }
            return .boolean(s.intervalProgress != nil)
        }
    }

    private var workoutLiveIntervalCurrentStepEntry: FactEntry {
        .fixed(
            key: "workout.live.interval.current_step",
            description: """
            Current interval step, with label, 1-based step number, total steps, elapsed seconds in this step, seconds remaining (timed step) or step_distance_remaining_m \
            (distance step), and the target: target_kind with target_zone, target_low_bpm/target_high_bpm, target_pace_sec_per_km or target_effort.
            """,
            valueType: "Record"
        ) {
            self.intervalCurrentStepRecord()
        }
    }

    private func intervalCurrentStepRecord() -> FactValue {
        guard let s = self.snapshot() else { return .missing(reason: .notRecorded, detail: "no workout active") }
        return WorkoutLiveNamespace.intervalStepFields(s)["interval_step"] ?? .missing(reason: .notRecorded, detail: "no interval plan bound")
    }

    private var workoutLiveIntervalNextStepEntry: FactEntry {
        .fixed(
            key: "workout.live.interval.next_step",
            description: "Label for the step that comes after the current one. Null when this is the final step.",
            valueType: "String"
        ) {
            guard let s = self.snapshot() else {
                return .missing(reason: .notRecorded, detail: "no workout active")
            }
            guard let p = s.intervalProgress else {
                return .missing(reason: .notRecorded, detail: "no interval plan bound")
            }
            return .from(p.nextStepLabel, detail: "this is the final step")
        }
    }

    // ── HRR capture state (post-stop window) ──────────────────
    private var workoutLiveHrrCaptureStatusEntry: FactEntry {
        .fixed(
            key: "workout.live.hrr_capture_status",
            description: """
            Coarse state of the post-Stop heart-rate-recovery capture window (which can run for up to 120 s after the user taps Stop). Values: 'capturing_or_active' (a workout is running or its post-Stop window is still open — \
            the drops may not be written yet) or 'idle' (no workout and no open window). It cannot tell whether the drops were saved; for the recorded HRR, read the finished workout. Use this when the user asks 'how's my HRR?' \
            immediately after stopping.
            """,
            valueType: "String"
        ) {
            // HRR capture state isn't published anywhere, so this derives a
            // coarse signal: the live-workout broker has a snapshot while a
            // workout runs, and the archive shows the post-Stop window.
            let open = services.liveWorkoutBroker.currentSnapshot() != nil || postStopHRRWindowOpen()
            return .string(open ? "capturing_or_active" : "idle")
        }
    }

    /// True while the most recent workout ended within the HRR capture window
    /// (plus the write grace the summary allows) and its drops have not been
    /// written yet. The broker is cleared at Stop, before the capture starts,
    /// so it cannot show this window.
    @MainActor private func postStopHRRWindowOpen(now: Date = Date()) -> Bool {
        let window = Double(WorkoutStatsCards.hrrCaptureWindowSec + WorkoutStatsCards.hrrWriteGraceSec)
        let archive = services.sessionArchive
        guard let entry = archive.store.entries.filter({ $0.sessionType == .workout }).max(by: { $0.date < $1.date }),
              let end = entry.endDate, now.timeIntervalSince(end) <= window,
              let session = archive.retrieveLightweightOrLog(entry.sessionId, caller: "WorkoutLiveCoachingNamespace.hrrCaptureStatus")
        else { return false }
        return session.workoutMetadata?.hrrSamples == nil
    }

    // MARK: - location.journey
    //
    // A named entry, a hoisted description constant and three resolver steps,
    // rather than one deeply nested element inside the `navigationEntries`
    // array literal. The description is a `static let` because its exact text
    // is the contract sent to the model — moving it must not reflow it.

    /// Journey shape, direction and recurrence for the active breadcrumb trail.
    private var journeyEntry: FactEntry {
        .fixed(
            key: "location.journey",
            description: Self.journeyDescription,
            valueType: "Record"
        ) {
            self.resolveJourney()
        }
    }

    private func resolveJourney() -> FactValue {
        let trail = services.breadcrumbStore.load()
        guard let trail else {
            return .missing(reason: .notRecorded, detail: "no active breadcrumb trail — journey intelligence runs on a Get Me Back trail; engage Get Me Back from the Fitness tab (a workout alone does not record one)")
        }
        guard let snap = JourneyIntelligenceService.snapshot(for: trail) else {
            return .missing(reason: .notYetComputed, detail: "trail too short to infer (need at least 3 fixes)")
        }
        var rec = Self.journeyRecord(from: snap)
        // Tier 2 recurrence — match the active trail against the archive's
        // historical patterns. Only emitted when >= 2 prior matching trails
        // exist in the bucket; otherwise the model gets nothing for this slot
        // and shouldn't fabricate a "your usual route" claim.
        if let recurrence = journeyRecurrence(for: trail) {
            rec["recurrence"] = recurrence
        }
        return .record(rec)
    }

    /// The always-present half of the journey record.
    static func journeyRecord(from snap: JourneyIntelligenceService.Snapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [
            "shape": .string(snap.shape.rawValue),
            "direction": .string(snap.direction.rawValue),
            "elapsed_seconds": .double(snap.elapsedSeconds),
            "path_length_meters": .double(snap.pathLengthMeters),
            "max_distance_from_origin_meters": .double(snap.maxDistanceFromOriginMeters)
        ]
        rec["crow_fly_to_origin_meters"] = snap.crowFlyToOriginMeters.map { .double($0) }
        rec["elapsed_at_farthest_seconds"] = snap.elapsedAtFarthestSeconds.map { .double($0) }
        rec["projected_total_seconds"] = snap.projectedTotalSeconds.map { .double($0) }
        rec["projected_remaining_seconds"] = snap.projectedRemainingSeconds.map { .double($0) }
        if let label = snap.originLabel, !label.isEmpty {
            rec["origin_label"] = .string(label)
        }
        return rec
    }

    /// nil when the trail does not match a historical cluster.
    func journeyRecurrence(for trail: BreadcrumbTrail) -> FactValue? {
        let archive = services.breadcrumbStore.loadArchive()
        guard let recurrence = RecurrenceClassifier.match(current: trail, archive: archive) else { return nil }
        return .record([
            "label": .string(recurrence.label),
            "prior_occurrences": .integer(recurrence.priorOccurrences),
            "median_duration_seconds": .double(recurrence.medianDurationSeconds),
            "median_path_length_meters": .double(recurrence.medianPathLengthMeters),
            "average_match_offset_meters": .double(recurrence.averageMatchOffsetMeters)
        ])
    }

    private static let journeyDescription = """
    [INTELLIGENCE] Where the user is heading, what shape the journey has, how long until they're done, AND whether this is a recurring route — derived from the active Get Me Back breadcrumb trail (a workout alone does not record one) \
    plus the breadcrumb archive. Returns: shape ('out_and_back_outbound' | 'out_and_back_returning' | 'loop' | 'point_to_point' | 'unknown'), direction ('toward_origin' | 'away_from_origin' | 'stationary' | 'unknown'), elapsed_seconds, \
    path_length_meters, crow_fly_to_origin_meters, max_distance_from_origin_meters, elapsed_at_farthest_seconds, projected_total_seconds (out-and-back only), projected_remaining_seconds (out-and-back only), origin_label, AND \
    when the route matches a historical pattern: recurrence { label (time of day and origin, e.g. 'morning route near Cedar Ln' — no weekday), prior_occurrences (count of matching trails in the archive), median_duration_seconds (typical duration), median_path_length_meters \
    (typical distance), average_match_offset_meters (how tightly the current shape matches the cluster — under 50m = strong match, 50-75m = loose). When recurrence is present the AI can say 'this is your usual morning \
    loop, you typically finish in 47 min'. Use for any 'where am I going / how long / am I almost back / is this my normal route' question. Returns notRecorded when Get Me Back is not engaged.
    """

}
