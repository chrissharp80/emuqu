// `@preconcurrency` on these imports: CoreLocation, MapKit, CoreBluetooth and
// WatchConnectivity predate Swift concurrency, so their delegate types and
// handler closures are not `Sendable` and every use of them raises a warning
// under `SWIFT_STRICT_CONCURRENCY`. The attribute tells the compiler the module
// is pre-concurrency and suppresses those specific warnings. It is inert at
// runtime and does not weaken checking of OUR types — it only stops Apple's
// un-annotated SDKs from drowning the real diagnostics.
@preconcurrency import CoreLocation
import Foundation
@preconcurrency import MapKit

// MARK: - RoadGeocodingService
//
// Reverse-geocodes the user's current GPS coordinate into human-readable
// road names ("Elm Street") + locality ("Springfield") + country, so the
// AI coach can say "climb on Elm Street in 0.3 miles" instead of "a
// climb ahead." Closes the geography gap the user raised — the AI has
// raw lat/lon in its context but no notion of road names without this.
//
// Backed by Apple's `CLGeocoder.reverseGeocodeLocation`. Free, on-device
// where possible, and gives us .thoroughfare / .locality / .country
// fields directly. NO third-party API key required.
//
// **Rate limiting**: Apple documents geocoding requests as rate-limited
// per app; going over fails with `kCLErrorNetwork`. We cache aggressively
// and funnel every call through one queue:
//   • Distance threshold — re-geocode only when the user has moved
//     ≥ 15 m since the last lookup.
//   • Time threshold — also re-geocode after 60 s even without movement
//     (handles the "stopped at a stoplight then turned onto a new road"
//     case).
//   • One lookup in flight per service, and one CLGeocoder call at a time
//     across every path, at least 1 s apart.
//   • Backoff — consecutive failures stretch the gap between calls
//     (5 s, 15 s, then 30 s); after 8 the per-tick refresh retries once
//     every 30 s until a lookup succeeds.
//
// Failures are silent. The AI gets `currentRoad = nil` and stays quiet
// rather than making up a street name.
@Observable
@MainActor
final class RoadGeocodingService {
    var current: RoadContext?
    var lastLookupCoord: CLLocationCoordinate2D?
    var lastLookupAt: Date?
    @ObservationIgnored private var inflightTask: Task<Void, Never>?
    /// The CLGeocoder call queued last; the next caller waits on it. See
    /// `queuedGeocoderCall`.
    @ObservationIgnored private var geocoderTail: Task<Void, Never>?
    /// Whether the lookup started last asked for cross-street enrichment, so
    /// an enriched request is not turned away by the gates after a road-name
    /// only one.
    @ObservationIgnored private var lastLookupEnriched = false
    var consecutiveFailures: Int = 0
    /// When we hit `backoffAfterFailures`, we don't permanently disable —
    /// we throttle to one lookup every `recoveryRetrySec` seconds and
    /// keep trying. Real CLGeocoder failures are usually transient
    /// (network blip, rate limit elsewhere on the device) and resolve
    /// within a minute. A permanent backoff would leave the AI without
    /// road context for the whole walk if the FIRST lookup failed.
    var backoffStartedAt: Date?
    /// Last road we logged a "no cross-street
    /// candidates" line for, so the steady-state failure (MapKit lacks
    /// cross-street data on this road) doesn't drown the log file.
    var lastNoCrossStreetRoad: String?
    /// Sticky "we're in a tile-data gap" flag — same throttle pattern
    /// as the cross-street miss above so the fallback log doesn't
    /// repeat every minute through a known-blank stretch.
    var tileSearchBlankActive: Bool = false

    /// A tighter threshold (3) let a run of transient blips at workout
    /// start permanently disable geocoding for the rest of the walk.
    /// 8 is forgiving without inviting runaway retry storms.
    private static let backoffAfterFailures = 8
    /// After backoff, try again every 30 seconds. Reset the failure
    /// counter on the next success so a recovered network gets us back
    /// to the 15 m / 60 s cadence.
    private static let recoveryRetrySec: TimeInterval = 30
    /// Movement threshold. The user crosses 15 m often enough that the
    /// road name stays current as they turn corners. Larger values
    /// (25 m, 50 m) return stale or incorrect street names: at a fast walk
    /// the user can cross 25 m in ~10 s — and at a corner crossing,
    /// the cached "previous road" still wins long enough for an AI
    /// query to use the wrong name. 15 m at a casual walk is ~10 s,
    /// at a fast walk ~5 s — well below typical chat round-trip.
    /// Apple's per-second rate cap can absorb the extra lookups.
    private static let movementThresholdMeters: Double = 15
    /// Time threshold. 60 s (rather than 120 s) catches the
    /// "stopped at a stoplight then turned onto a new road" case
    /// faster.
    private static let timeThresholdSec: TimeInterval = 60

    let geocoder = CLGeocoder()
    /// The thread-safe cache every resolved address is mirrored into, and
    /// the last GPS fix an override anchors the movement gate at.
    let ambientLocationService: AmbientLocationService
    /// The OSM road graph cross-streets are looked up in.
    let roadGraph: RoadGraphService

    init(ambientLocationService: AmbientLocationService, roadGraph: RoadGraphService) {
        self.ambientLocationService = ambientLocationService
        self.roadGraph = roadGraph
    }

    // Rate floor across every path.
    //
    // The per-cell time + movement gates (60 s / 15 m) cover the per-tick
    // case but don't cap aggregate calls on their own: the workout ticker,
    // AI tool calls and one-shot lookups can all ask at once.
    // `lastGeocoderCallAt` tracks the last call across ALL paths, and
    // `queuedGeocoderCall` keeps them at least 1 s apart, one at a time.
    var lastGeocoderCallAt: Date?
    private let minSecondsBetweenAnyCalls: TimeInterval = 1.0

    /// Backoff delay after failed calls. `kCLErrorNetwork` signals "rate
    /// limited, back off and try again later", so the floor grows 5 s →
    /// 15 s → 30 s and resets on the next success. It stops at the 30 s
    /// recovery cadence so a queued caller is never held for minutes. It
    /// holds back the ambient and one-shot reverse lookups only: a forward
    /// geocode is the user asking for an address now, so it waits for the
    /// 1 s floor alone.
    private func backoffDelaySec() -> TimeInterval {
        switch consecutiveFailures {
        case 0: return 0
        case 1: return 5
        case 2: return 15
        default: return Self.recoveryRetrySec
        }
    }

    /// Run one CLGeocoder call in turn. Each caller waits for the call queued
    /// before it to finish, then for the rate floor, then makes its call. A
    /// `CLGeocoder` serves one request at a time — a concurrent second request
    /// fails and counts toward the backoff — and callers that read
    /// `lastGeocoderCallAt` side by side would all sleep the same amount and
    /// fire together. `honoringBackoff: false` waits for the 1 s floor but
    /// not the failure backoff.
    func queuedGeocoderCall<T: Sendable>(
        honoringBackoff: Bool = true, _ call: @escaping @MainActor () async -> T
    ) async -> T {
        let previous = geocoderTail
        let turn = Task { @MainActor in
            await previous?.value
            await self.respectRateFloor(honoringBackoff: honoringBackoff)
            self.lastGeocoderCallAt = Date()
            return await call()
        }
        geocoderTail = Task { @MainActor in _ = await turn.value }
        return await turn.value
    }

    /// Single-funnel CLGeocoder reverse-geocode, through
    /// `queuedGeocoderCall` like every CLGeocoder call in the app, so the
    /// 1 s floor, the backoff and the one-at-a-time rule apply across all
    /// paths.
    ///
    /// Returns nil on rate-limit, timeout, error, cancellation or
    /// no-placemark; each but the app's own cancellation counts toward the
    /// backoff, as the ambient path counts them (`noteFailure`). Caller is
    /// expected to fall back to a cached value gracefully.
    func reverseGeocodeQueued(_ location: CLLocation) async -> CLPlacemark? {
        let outcome = await queuedGeocoderCall {
            await self.geocoderRequest {
                try await self.geocoder.reverseGeocodeLocation(location)
            }
        }
        guard case let .placemarks(found) = outcome, let placemark = found.first else {
            noteFailure(outcome, context: "reverse")
            return nil
        }
        noteSuccess()
        return placemark
    }

    /// Single-funnel forward geocode. Same rationale as
    /// the reverse path. Used by `geocodeAddress` (AI's "set my
    /// address" / "I'm at 1600 Pennsylvania Ave" action) and by
    /// `DirectionsService` for "take me to <X>" routing.
    func forwardGeocodeQueued(_ query: String) async -> [CLPlacemark]? {
        let outcome = await queuedGeocoderCall(honoringBackoff: false) {
            await self.geocoderRequest {
                try await self.geocoder.geocodeAddressString(query)
            }
        }
        guard case let .placemarks(found) = outcome else {
            noteFailure(outcome, context: "forward")
            return nil
        }
        noteSuccess()
        return found
    }

    /// Seconds one CLGeocoder request may take before it is given up on.
    private static let geocoderRequestTimeoutSec: TimeInterval = 5.0

    /// One CLGeocoder request, given up on after `geocoderRequestTimeoutSec`
    /// (`Deadline.race`), with its result or failure kept as a
    /// `GeocodeOutcome`. Giving up stops the waiting but not the request,
    /// and a CLGeocoder serves one request at a time: the next queued call,
    /// a second later, would fail against the one still running. So a
    /// request still running when no placemarks came back is cancelled here,
    /// before the queue's next turn; that cancellation reaches the next call
    /// as `kCLErrorGeocodeCanceled`, which the backoff does not count.
    func geocoderRequest(_ request: @Sendable @escaping () async throws -> [CLPlacemark]) async -> GeocodeOutcome {
        let outcome: GeocodeOutcome
        do {
            let timeout = DeadlineExpired(seconds: Self.geocoderRequestTimeoutSec)
            outcome = GeocodeOutcome(placemarks: try await Deadline.race(seconds: Self.geocoderRequestTimeoutSec, timeout: timeout, operation: request))
        } catch {
            outcome = GeocodeOutcome(error: error)
        }
        if !outcome.isAnswer, geocoder.isGeocoding {
            geocoder.cancelGeocode()
        }
        return outcome
    }

    /// Sleep just enough to honor the cross-call floor + active
    /// backoff (the floor alone when `honoringBackoff` is false).
    /// Cooperatively cancellable. Called only from `queuedGeocoderCall`.
    private func respectRateFloor(honoringBackoff: Bool) async {
        let floor = honoringBackoff ? max(minSecondsBetweenAnyCalls, backoffDelaySec()) : minSecondsBetweenAnyCalls
        guard let last = lastGeocoderCallAt else { return }
        let elapsed = Date().timeIntervalSince(last)
        let wait = floor - elapsed
        guard wait > 0 else { return }
        await sleepQuietly(UInt64(wait * 1_000_000_000), context: "respectRateFloor")
    }

    /// Counts a call that gave no placemark toward the backoff, unless it
    /// was cancelled by the app itself (`GeocodeOutcome.countsTowardBackoff`).
    /// The log carries the outcome, with the error code for a failure.
    func noteFailure(_ outcome: GeocodeOutcome, context: String) {
        guard outcome.countsTowardBackoff else {
            debugLog("[RoadGeocoding] geocoder call \(context) \(outcome.logDescription) — not counted toward backoff", level: .info)
            return
        }
        consecutiveFailures += 1
        if consecutiveFailures >= Self.backoffAfterFailures, backoffStartedAt == nil {
            backoffStartedAt = Date()
        }
        debugLog("[RoadGeocoding] geocoder call \(context) failed (\(outcome.logDescription)) — consecutiveFailures=\(consecutiveFailures) backoffDelay=\(Int(backoffDelaySec()))s", level: .info)
    }

    /// A call answered with placemarks: the backoff resets.
    func noteSuccess() {
        consecutiveFailures = 0
        backoffStartedAt = nil
    }

    /// Primary AI-tool accessor. Returns the cached
    /// `current` ONLY if it's within `maxDistanceMeters` of the
    /// supplied location. Triggers a non-blocking refresh in the
    /// background so the NEXT call sees fresh data. Does NOT block
    /// the caller. Returns nil only when no cache exists at all OR
    /// the cache is from far enough away that quoting it would
    /// surface the wrong street.
    ///
    /// Distance, not age, is the validity axis for the AI's "where am I"
    /// tools: street names age with distance, not seconds.
    func cachedIfCloseTo(_ location: CLLocation, maxDistanceMeters: Double = cachedAddressMaxDistanceMeters) -> RoadContext? {
        // Always kick a refresh in the background — refreshIfNeeded
        // is itself rate-floor + in-flight gated, so back-to-back
        // calls collapse cheaply.
        refreshIfNeeded(for: location)
        guard let context = current else { return nil }
        return context.isValid(at: location, maxDistanceMeters: maxDistanceMeters) ? context : nil
    }

    /// Distance helper for cache-validity checks. Streets typically run
    /// 30-150 m segment-to-intersection; 100 m comfortably covers the
    /// user's current block AND most adjacent blocks (the road name is
    /// almost certainly the same one). A stricter 25 m meant any cache-hit
    /// beyond ten paces from the original fix returned nil and the AI saw
    /// "no road" — even though the fresh fix on disk would have resolved
    /// to the same name.
    ///
    /// 100 m is tight enough that the wrong-block
    /// case (user just crossed an intersection) still misses the cache
    /// and triggers a fresh tile lookup; loose enough that "I'm 60 m
    /// down the same street" is a hit. The per-tick refresh inside
    /// `refreshIfNeeded` (15 m / 60 s) keeps `current` fresh on its
    /// own cadence; this constant only governs when a stale-but-close
    /// cache value is acceptable for an AI tool call.
    ///
    /// `nonisolated` so the value can be used as a default parameter
    /// expression on the @MainActor-isolated `cachedIfCloseTo` method
    /// (default-parameter expressions evaluate in the caller's
    /// isolation context, which can be nonisolated).
    nonisolated static let cachedAddressMaxDistanceMeters: Double = 100

    struct RoadContext: Equatable, Sendable {
        static func == (lhs: RoadContext, rhs: RoadContext) -> Bool {
            lhs.road == rhs.road
                && lhs.locality == rhs.locality
                && lhs.administrativeArea == rhs.administrativeArea
                && lhs.country == rhs.country
                && lhs.countryCode == rhs.countryCode
                && lhs.nearestCrossStreet == rhs.nearestCrossStreet
                && lhs.subLocality == rhs.subLocality
                && lhs.subAdministrativeArea == rhs.subAdministrativeArea
                && lhs.postalCode == rhs.postalCode
                && lhs.timeZoneIdentifier == rhs.timeZoneIdentifier
                && lhs.areaOfInterest == rhs.areaOfInterest
                && lhs.subdivision == rhs.subdivision
                && lhs.observedAt == rhs.observedAt
                && lhs.observedAtCoord.latitude == rhs.observedAtCoord.latitude
                && lhs.observedAtCoord.longitude == rhs.observedAtCoord.longitude
        }

        /// Street/road name where the user currently is ("Elm Street",
        /// "US-441"). nil when the geocoder has no street-level match for
        /// the coordinate (water, wilderness, brand-new road).
        let road: String?
        /// City / town / village name. Almost always populated unless
        /// the user is genuinely in the middle of nowhere.
        let locality: String?
        /// State or province name (US: "Illinois"; UK: "Greater London").
        let administrativeArea: String?
        /// Country name. Useful for the AI to know whether to default to
        /// imperial vs metric phrasing in spoken output even when the user
        /// hasn't set it explicitly.
        let country: String?
        /// ISO country code ("US", "GB"). For programmatic decisions.
        let countryCode: String?
        /// Name of the closest cross street to the user's
        /// current position, distinct from `road`. Resolved via
        /// `MKLocalSearch` with an `.address` query in a small radius
        /// (~200 m). Lets the AI answer "what's the nearest intersection"
        /// with a real name ("Maple Ave & Oak St") instead of
        /// guessing or saying "I don't have that data". Nil when the
        /// search returned nothing nearby (rural areas, parks, water),
        /// or while the lookup hasn't completed yet.
        let nearestCrossStreet: String?
        /// Additional CLPlacemark fields the AI can quote
        /// when the user asks "what neighborhood am I in" / "what's the
        /// zip code here" / "is this in the same time zone as where
        /// I'm going". All optional; populated when the geocoder returns
        /// them, nil when the legacy / fallback lookup paths don't.
        let subLocality: String?
        let subAdministrativeArea: String?
        let postalCode: String?
        let timeZoneIdentifier: String?
        let areaOfInterest: String?
        /// Community-mapped subdivision / neighborhood name. Nothing fills
        /// it: the OSM Nominatim lookup that did is not run (see
        /// `enrich` in RoadGeocodingService+Lookup.swift), so it is nil and
        /// readers fall back to `subLocality` / `areaOfInterest`. When
        /// populated it is the preferred answer to "what neighborhood am I
        /// in".
        let subdivision: String?
        /// When this context was resolved.
        let observedAt: Date
        /// The coordinate the lookup was performed at. Lets callers tell
        /// "this is for where you are right now" vs "this is from 200 m ago."
        let observedAtCoord: CLLocationCoordinate2D

        init(
            road: String?,
            locality: String?,
            administrativeArea: String?,
            country: String?,
            countryCode: String?,
            nearestCrossStreet: String?,
            subLocality: String? = nil,
            subAdministrativeArea: String? = nil,
            postalCode: String? = nil,
            timeZoneIdentifier: String? = nil,
            areaOfInterest: String? = nil,
            subdivision: String? = nil,
            observedAt: Date,
            observedAtCoord: CLLocationCoordinate2D
        ) {
            self.road = road
            self.locality = locality
            self.administrativeArea = administrativeArea
            self.country = country
            self.countryCode = countryCode
            self.nearestCrossStreet = nearestCrossStreet
            self.subLocality = subLocality
            self.subAdministrativeArea = subAdministrativeArea
            self.postalCode = postalCode
            self.timeZoneIdentifier = timeZoneIdentifier
            self.areaOfInterest = areaOfInterest
            self.subdivision = subdivision
            self.observedAt = observedAt
            self.observedAtCoord = observedAtCoord
        }

        /// Compact one-line address ("Elm Street, Springfield, IL, US")
        /// suitable for the AI to read back to the user verbatim. Skips
        /// nil components.
        var compactAddress: String {
            let parts = [road, locality, administrativeArea, countryCode]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            return parts.joined(separator: ", ")
        }

        /// "Maple Ave & Oak St"-style intersection label,
        /// computed when both the current road AND nearest cross are
        /// known. Returns nil otherwise so the AI doesn't speak a
        /// half-sentence.
        var nearestIntersection: String? {
            guard let road, let cross = nearestCrossStreet,
                  !RoadGeocodingService.isSameStreet(road, cross)
            else { return nil }
            return "\(road) & \(cross)"
        }

        /// Distance-based validity check (not a time-based
        /// "maxAgeSec" gate). Street names don't expire with
        /// time, they expire with distance. A 5-minute-old answer is
        /// still correct if the user hasn't moved; a 5-second-old
        /// answer is wrong if the user just crossed an intersection.
        ///
        /// Default 25 m keeps the cache valid as long as the user is
        /// on the same street segment with high confidence.
        func isValid(at location: CLLocation, maxDistanceMeters: Double = 25) -> Bool {
            let origin = CLLocation(
                latitude: observedAtCoord.latitude,
                longitude: observedAtCoord.longitude
            )
            return origin.distance(from: location) <= maxDistanceMeters
        }
    }

    /// A full lookup once the user has moved 15 m or 60 s have passed (and
    /// recovery backoff allows one). Inside those gates, an enriched request
    /// after a road-name-only lookup (the launch prewarm, an ambient
    /// refresh) runs just the cross-street lookup against the road already
    /// resolved, so the workout ticker's cross street is not lost and the
    /// road pipeline is not run again.
    func refreshIfNeeded(for location: CLLocation?, enrichCrossStreet: Bool = true) {
        guard let loc = location, inflightTask == nil else { return }
        if movedFar(from: loc) || agedOut() {
            guard !inRecoveryBackoff() else { return }
            startLookupIfIdle(at: loc, enrichCrossStreet: enrichCrossStreet)
        } else if enrichCrossStreet, !lastLookupEnriched {
            startCrossStreetIfIdle(at: loc)
        }
    }

    /// Recovery-mode backoff. After `backoffAfterFailures` consecutive
    /// failures, we don't give up — we throttle to one lookup every
    /// `recoveryRetrySec` seconds. The previous "permanent backoff for the
    /// workout" left the AI without road context for the whole walk if the
    /// first 3 lookups happened to fail.
    ///
    /// When the recovery-retry window is open this returns false (attempt one
    /// more lookup) and restamps the window. The failure counter is NOT reset
    /// until a lookup actually succeeds.
    private func inRecoveryBackoff() -> Bool {
        guard consecutiveFailures >= Self.backoffAfterFailures else { return false }
        if let started = backoffStartedAt,
           Date().timeIntervalSince(started) < Self.recoveryRetrySec {
            return true
        }
        backoffStartedAt = Date()
        return false
    }

    /// Movement gate.
    private func movedFar(from loc: CLLocation) -> Bool {
        guard let prev = lastLookupCoord else { return true }
        let prevLoc = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
        return prevLoc.distance(from: loc) >= Self.movementThresholdMeters
    }

    /// Time gate (catches "turned a corner without moving the threshold").
    private func agedOut() -> Bool {
        guard let last = lastLookupAt else { return true }
        return Date().timeIntervalSince(last) >= Self.timeThresholdSec
    }

    /// Prewarm at app launch.
    ///
    /// Without it, the geocoding pipeline (tile search + CLGeocoder
    /// fallback + cross-street search) kicks off on the FIRST GPS fix
    /// delivered to the workout ticker, and the 5 s tile timeout + 5 s
    /// geocoder timeout + 4 cross-street MKLocalSearch round trips mean
    /// the AI's road context takes 10–20 s to materialise — the app
    /// feels stuck after tapping Start. The user's read on this is:
    /// "this should be done when the app loads, not when I tap Start."
    ///
    /// This method takes a one-shot location (from `CLLocationManager
    /// .requestLocation()` at launch) and runs the same pipeline so
    /// `current` is populated before the user gets near the Start
    /// button. The first enriched per-tick `refreshIfNeeded` then looks up
    /// only the cross street; after that the per-tick refresh no-ops until
    /// the user has moved >15 m or 60 s have passed — which is correct,
    /// because we already have a fresh cache.
    ///
    /// Safe to call multiple times: shares the same `inflightTask`
    /// guard as `refreshIfNeeded`, so concurrent calls collapse.
    /// Treat as a normal lookup — populate `current`, `lastLookupAt`,
    /// `lastLookupCoord` so the next workout tick's refresh sees a
    /// fresh cache.
    ///
    /// Skip the cross-street enrichment
    /// during prewarm. The overpass-api fetch (RoadGraphService) hits
    /// an external server that's both rate-limited and occasionally
    /// unreachable, and a 60 s NSURLErrorTimedOut during the launch window
    /// queues up against dashboard rendering, training-cache refresh, iCloud sync, and
    /// archive migrations all firing in the same 10 s. Cross-street
    /// is enrichment, not a core "where am I" need; computing it on
    /// first AI interaction or first workout tick is fast enough that
    /// the user never notices, and keeps the launch path off the
    /// cooperative pool.
    func prewarm(at location: CLLocation) {
        startLookupIfIdle(at: location, enrichCrossStreet: false)
    }

    /// A full lookup (road, then the cross street when `enrichCrossStreet`).
    private func startLookupIfIdle(at location: CLLocation, enrichCrossStreet: Bool) {
        startIfIdle(enriched: enrichCrossStreet) { service in
            await service.performLookup(at: location, enrichCrossStreet: enrichCrossStreet)
        }
    }

    /// Only the cross street, against the road already resolved.
    private func startCrossStreetIfIdle(at location: CLLocation) {
        startIfIdle(enriched: true) { service in
            await service.refreshNearestCrossStreet(for: location, currentRoad: service.current?.road)
        }
    }

    /// One lookup at a time: concurrent callers collapse onto `inflightTask`,
    /// which clears itself when the lookup finishes.
    private func startIfIdle(enriched: Bool, _ work: @escaping @Sendable @MainActor (RoadGeocodingService) async -> Void) {
        guard inflightTask == nil else { return }
        lastLookupEnriched = enriched
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await work(self)
        }
        inflightTask = task
        Task { [weak self] in
            await task.value
            self?.clearInflightTask(task)
        }
    }

    /// Release the in-flight slot, but only while it still holds `task`: a
    /// `reset()` may have cancelled it and a newer lookup taken the slot.
    private func clearInflightTask(_ task: Task<Void, Never>) {
        if inflightTask == task { inflightTask = nil }
    }

    /// Reset between workouts so the next session starts with a clean
    /// failure counter.
    ///
    /// Deliberately keeps `current` / `lastLookupCoord` / `lastLookupAt`.
    /// Wiping them would throw away the app-launch prewarm (and any
    /// cache from a workout that just ended a few seconds ago),
    /// forcing the first GPS fix of the new workout to pay the full
    /// 10–20 s geocoding pipeline cost again. Stale cache isn't a
    /// problem in practice: the time-gate (>60 s) and movement-gate
    /// (>15 m) inside `refreshIfNeeded` already cause a refresh when
    /// the cached context is out-of-date. So only the failure state
    /// is reset.
    ///
    /// The cancelled lookup checks for cancellation before it publishes, so
    /// it cannot overwrite a newer lookup's `current` after this.
    func reset() {
        inflightTask?.cancel()
        inflightTask = nil
        consecutiveFailures = 0
        backoffStartedAt = nil
    }

    /// Delete All My Data: drop the road context (street, postcode,
    /// neighbourhood) and the coordinate and time it was looked up for, and
    /// stop a lookup in flight from publishing a new one, so
    /// `cachedIfCloseTo` cannot hand the assistant the purged location. The
    /// failure state goes with it (`reset()`).
    func forgetAfterPurge() {
        reset()
        current = nil
        lastLookupCoord = nil
        lastLookupAt = nil
        lastNoCrossStreetRoad = nil
    }

    // MARK: - One-shot lookups (route through the shared queued
    // geocoder so they share its rate floor)

    /// One-shot reverse geocode of a coordinate, returning just the
    /// thoroughfare string. Used by SavedRoute climb-naming.
    /// Goes through `reverseGeocodeQueued` so each call participates
    /// in the rate floor / backoff state.
    func resolveRoadName(at coord: CLLocationCoordinate2D) async -> String? {
        let location = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        return await reverseGeocodeQueued(location)?.thoroughfare
    }

    /// Forward-geocode a free-text address into a `RoadContext`. Used
    /// by the AI's `location.set_address` + `directions.routeTo`
    /// actions. Goes through `forwardGeocodeQueued`.
    func geocodeAddress(_ query: String) async -> RoadContext? {
        guard let placemarks = await forwardGeocodeQueued(query),
              let p = placemarks.first,
              let loc = p.location
        else { return nil }
        // nearestCrossStreet is nil: not computed for forward-geocode overrides.
        return Self.context(from: p, at: loc.coordinate)
    }

    /// Override the ambient road context with a user-supplied one.
    /// Called by the AI's `location.set_address` action when the user
    /// tells the AI where they are (because GPS-driven reverse
    /// geocoding is failing). Updates `current` so all downstream
    /// reads (live snapshot, AI facts) see the user-asserted address
    /// until the next ambient lookup overrides it. Safe to call from
    /// any async context.
    ///
    /// The movement gate is anchored at the user's last GPS fix, not at the
    /// asserted address: anchored at the address, the next tick's fix read
    /// as "moved far" and an ambient lookup replaced the override at once.
    /// It stands until the user moves 15 m or 60 s pass.
    func overrideContext(_ context: RoadContext) {
        let ambient = ambientLocationService
        current = context
        ambient.recordResolvedAddress(context)
        lastLookupCoord = ambient.cachedLocation()?.coordinate ?? context.observedAtCoord
        lastLookupAt = Date()
        consecutiveFailures = 0
        backoffStartedAt = nil
    }
}
