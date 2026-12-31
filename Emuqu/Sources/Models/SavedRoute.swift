import CoreLocation
import Foundation
import os
import UIKit

// MARK: - SavedRoute
//
// A user-curated entry in the route library. Distinct from a one-off
// `Route` (loaded from a GPX) and from a workout's recorded track:
// these are the routes the user explicitly told the app "remember this,
// I do it regularly." Each has a user-chosen name ("Daily 1", "Long
// loop", "Saturday hill") and gets matched against future workouts both
// forwards AND reversed — same physical loop, either direction.
//
// Lives separately from sessions so saving a workout to the library
// doesn't depend on / mutate the session's archive entry. The polyline
// is stored encoded (same codec as session.workoutMetadata.gpsPolyline)
// to keep the file small for users with many saved routes.
struct SavedRoute: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    /// User-chosen name. Free text; no constraint.
    var name: String
    /// When the user added it to the library.
    let createdAt: Date
    /// Sport this route is bound to. Recognition only matches against
    /// routes for the same sport — a "Daily walk" loop won't recognise
    /// when the user is biking it, even if the path overlaps.
    let sport: Sport
    /// Encoded polyline (same format as WorkoutMetadata.gpsPolyline) so
    /// the route can be reconstructed any time without a separate decoder.
    let encodedPolyline: Data
    /// Cached precomputes from the polyline so recognition + UI don't
    /// re-derive every tick. All filled at save time.
    let totalDistanceMeters: Double
    let totalAscentMeters: Double
    let totalDescentMeters: Double
    /// Number of climbs in the saved route — used by the live banner
    /// ("3 climbs ahead") without needing to re-decode the polyline.
    let climbCount: Int
    /// The fixes of `encodedPolyline` that begin a new recorded segment
    /// (`WorkoutMetadata.gpsSegmentStarts`). Nil for one segment.
    var segmentStarts: [Int]?

    /// Climbs with road names resolved via reverse geocoding. Populated
    /// by the background enrichment task in `SavedRouteStore` after the
    /// user saves the route. nil before enrichment completes (live
    /// recognition still gets a usable Route via climb detection on the
    /// polyline — the road names just won't be there yet). Persisted so
    /// the geocoding work is one-shot per saved route, not redone every
    /// time the user runs the loop.
    var enrichedClimbs: [Route.Climb]?

    /// True when the polyline is a route read from an Apple Watch workout in
    /// Apple Health (`WorkoutMetadata.routeFromAppleHealth` of the workout it
    /// was saved from); false for a route the phone recorded or a trail. Nil
    /// for a route saved before where it came from was kept: a route saved
    /// from a workout whose route a crash recovery read from the Watch looks
    /// the same, and the route records no workout to tell by. Such a route,
    /// and one marked true, is not given to a provider that may train on its
    /// input (`mayBeFromAppleHealth`, `HealthDataShaping.savedRoutes`).
    var routeFromAppleHealth: Bool?

    /// Whether the polyline is, or may be, a route read from Apple Health:
    /// marked so, or saved without saying (`routeFromAppleHealth`).
    var mayBeFromAppleHealth: Bool {
        routeFromAppleHealth != false
    }

    /// Decode the polyline into a runnable `Route` (with climbs detected
    /// and cumulative distances baked in). Lazy because the live workout
    /// only needs this once per session — at the moment recognition fires.
    /// If `enrichedClimbs` is present, it replaces the freshly-detected
    /// climbs so the road-name annotations land in the live topology. The
    /// route is marked from Apple Health when this one may be
    /// (`mayBeFromAppleHealth`).
    func toRoute() -> Route {
        let track = GPXExporter.decode(polyline: encodedPolyline, startDate: createdAt)
        var route = Route.fromGPX(name: name, track: track, segmentStarts: segmentStarts ?? [])
        route.fromAppleHealth = mayBeFromAppleHealth
        guard let enriched = enrichedClimbs, !enriched.isEmpty else { return route }
        // Replace the auto-detected climbs with the enriched ones; the
        // rest of the Route (trackpoints, cumulative distances, totals)
        // stays as computed from the polyline.
        return Route(
            id: route.id,
            name: route.name,
            trackpoints: route.trackpoints,
            cumulativeDistanceMeters: route.cumulativeDistanceMeters,
            climbs: enriched,
            totalDistanceMeters: route.totalDistanceMeters,
            totalAscentMeters: route.totalAscentMeters,
            totalDescentMeters: route.totalDescentMeters,
            segmentStarts: route.segmentStarts,
            fromAppleHealth: mayBeFromAppleHealth
        )
    }

    /// Build a SavedRoute from a finished workout. Pulls the encoded
    /// polyline straight off the metadata — no re-encoding — so save is
    /// fast even on a long route. It records where the route came from: from
    /// Apple Health when the workout's route was read from there, else the
    /// phone's.
    static func from(session: HRVSession, name: String) -> SavedRoute? {
        guard let meta = session.workoutMetadata else { return nil }
        guard let polyline = meta.gpsPolyline else { return nil }
        let track = GPXExporter.decode(polyline: polyline, startDate: session.startDate)
        guard track.count >= 2 else { return nil }
        let starts = meta.gpsSegmentStarts(count: track.count)
        let route = Route.fromGPX(name: name, track: track, segmentStarts: starts)
        return SavedRoute(
            id: UUID(),
            name: name,
            createdAt: Date(),
            sport: meta.sport,
            encodedPolyline: polyline,
            totalDistanceMeters: route.totalDistanceMeters,
            totalAscentMeters: route.totalAscentMeters,
            totalDescentMeters: route.totalDescentMeters,
            climbCount: route.climbs.count,
            segmentStarts: route.segmentStarts,
            routeFromAppleHealth: meta.routeMayBeFromAppleHealth
        )
    }
}

// MARK: - SavedRouteStore
//
// Persists the user's named route library to disk. Single JSON file in
// Application Support — small, infrequently-written, easy to back up to
// iCloud later. Owns its own queue so writes don't fight with the live
// recording path.
@Observable
@MainActor
final class SavedRouteStore {
    static let shared = SavedRouteStore()

    private(set) var routes: [SavedRoute] = []

    private let storeURL: URL

    /// Set when the store file exists but could not be read (iOS file
    /// protection while locked). While true, `save()` first tries the read
    /// again and refuses to write if it still fails, so we never overwrite
    /// the good-but-unreadable file with an empty (or lossy) library. A
    /// successful read, an absent file, or an undecodable file that has been
    /// set aside clears it. Mirrors `SettingsManager`'s file-absent-vs-
    /// unreadable distinction.
    private var loadFailed = false

    /// Where `load()` sets aside a store file it read but could not decode.
    private static let undecodableBackupName = "saved_routes.undecodable.json"

    /// Serial, newest-wins writer: saves land in the order they were made, so
    /// a rename followed by a delete cannot leave the deleted route on disk.
    /// The routes trace where the user runs from, so the file is sealed and
    /// gets an explicit protection class, as the contacts file does.
    /// Not private, so a test can wait on its queue.
    let writer: LatestWinsFileWriter<[SavedRoute]>

    /// Retries a load that file protection blocked (a background launch
    /// before first unlock) once the device is unlocked.
    @ObservationIgnored private let unlockObservers = NotificationTokens()
    @ObservationIgnored private var observingUnlock = false

    /// Delete All My Data: drops the in-memory copy so nothing reads it
    /// afterwards, and discards any pending write (removing the file again if
    /// one landed after the purge deleted it).
    func forgetAfterPurge() {
        routes = []
        loadFailed = false
        writer.discard()
    }

    /// Stored in the shared App Group container, alongside the settings
    /// file, after copying across a legacy Application Support file.
    /// `storeURL` lets a test use its own file instead, with no migration.
    init(storeURL: URL? = nil) {
        let url = storeURL ?? AppConfig.sharedContainerURL().appendingPathComponent("saved_routes.json")
        if storeURL == nil { Self.migrateLegacyStoreIfNeeded(to: url) }
        self.storeURL = url
        self.writer = LatestWinsFileWriter(
            url: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication], label: "savedRoutes"
        )
        load()
        if loadFailed { installProtectedDataObserver() }
    }

    /// Retries the failed load once the file may be readable.
    private func installProtectedDataObserver() {
        guard !observingUnlock else { return }
        observingUnlock = true
        unlockObservers.observeProtectedDataMayBeAvailable { [weak self] in
            Task { @MainActor in self?.retryLoadAfterUnlock() }
        }
    }

    /// Reload the library that was unreadable while locked, and save it.
    private func retryLoadAfterUnlock() {
        guard recoverBlockedLoad() else { return }
        save()
    }

    /// False while the library file exists but still cannot be read (the
    /// phone has not been unlocked since a restart, or a damaged file could
    /// not be set aside): `routes` is then incomplete and changes made now
    /// are not saved. Retries the read first, as `save()` does.
    func isLibraryReadable() -> Bool {
        recoverBlockedLoad()
    }

    /// Reads the library again after a failed read, keeping the routes added
    /// in memory since. True when the read now succeeds (the protected-data
    /// observer is then removed); false when it still fails.
    private func recoverBlockedLoad() -> Bool {
        guard loadFailed else { return true }
        let addedWhileLocked = routes
        load()
        guard !loadFailed else { return false }
        let known = Set(routes.map(\.id))
        routes.append(contentsOf: addedWhileLocked.filter { !known.contains($0.id) })
        unlockObservers.removeAll()
        observingUnlock = false
        return true
    }

    /// Copy the legacy Application Support file into the App Group when no
    /// App Group copy exists yet.
    private static func migrateLegacyStoreIfNeeded(to appGroupURL: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: appGroupURL.path),
              let legacySupport = attempt("savedRoutes.legacyDir", {
                  try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
              })
        else { return }
        let legacyURL = legacySupport.appendingPathComponent("saved_routes.json")
        guard fm.fileExists(atPath: legacyURL.path) else { return }
        do {
            try fm.copyItem(at: legacyURL, to: appGroupURL)
            debugLog("[SavedRouteStore] Migrated saved_routes.json from Application Support → App Group container")
        } catch {
            debugLog("[SavedRouteStore] Migration copy failed: \(error)")
        }
    }

    /// Add a new route to the library. Names don't need to be unique —
    /// the user might genuinely have "Loop A" twice if they reuse the
    /// name. We store by ID, render by name; collision is the user's
    /// problem to spot.
    ///
    /// False, adding nothing, while the library cannot be read
    /// (`isLibraryReadable`): the route could not be saved, and a route kept
    /// only in memory would show as saved until the app next starts.
    @discardableResult
    func add(_ route: SavedRoute) -> Bool {
        guard isLibraryReadable() else { return false }
        routes.append(route)
        save()
        return true
    }

    /// False, changing nothing, while the library cannot be read
    /// (`isLibraryReadable`): the rename could not be saved.
    @discardableResult
    func rename(id: UUID, to newName: String) -> Bool {
        guard isLibraryReadable() else { return false }
        guard let idx = routes.firstIndex(where: { $0.id == id }) else { return true }
        routes[idx].name = newName
        save()
        return true
    }

    /// Writes the library without the route at once, after removing the
    /// set-aside copy of an older undecodable file (which can hold the route
    /// too). True once that is on disk. False, with `routes` unchanged, while
    /// the library cannot be read (`isLibraryReadable`) or when the copy's
    /// removal or the write failed: the route is still stored.
    @discardableResult
    func remove(id: UUID) -> Bool {
        guard isLibraryReadable() else { return false }
        let remaining = routes.filter { $0.id != id }
        let backup = storeURL.deletingLastPathComponent().appendingPathComponent(Self.undecodableBackupName)
        guard writer.replaceNow(with: remaining, removing: backup) else { return false }
        routes = remaining
        return true
    }

    /// Geocode each climb's start coordinate into a road name and
    /// persist the enriched climbs back onto the route. Designed to be
    /// fire-and-forget from the post-workout "Add to my route library"
    /// flow — the user doesn't wait on it; road names appear once the
    /// background task finishes (typically within 5–15 s for a 5-climb
    /// route, longer if Apple's geocoder rate-limits us).
    ///
    /// Idempotent: running on an already-enriched route is a no-op.
    /// Per-climb failures (geocoder returns no match for the coordinate)
    /// silently leave that climb's roadName as nil — better than
    /// fabricating a wrong street name.
    func enrichWithRoadNames(routeID: UUID, geocoder: RoadGeocodingService) {
        Task { [weak self] in
            guard let self else { return }
            guard let route = self.routes.first(where: { $0.id == routeID }) else { return }
            if route.enrichedClimbs != nil { return }
            let runtimeRoute = route.toRoute()
            guard !runtimeRoute.climbs.isEmpty else { return }
            let enriched = await Self.climbsWithRoadNames(on: runtimeRoute, geocoder: geocoder)
            await MainActor.run { [enriched] in
                self.applyEnrichedClimbs(enriched, to: routeID)
            }
        }
    }

    /// Resolve the coordinate for each climb's start using the trackpoints +
    /// cumulative distances, picking the trackpoint closest to the climb's
    /// `startDistanceMeters`, then reverse-geocode it.
    ///
    /// Paced deliberately — Apple's CLGeocoder is rate-limited at ~50 reqs/min
    /// device-wide. A 600 ms gap is a ~100 reqs/min ceiling, but a route only
    /// needs 2–8 lookups, so bursts stay safely under.
    private static func climbsWithRoadNames(on route: Route, geocoder: RoadGeocodingService) async -> [Route.Climb] {
        var enriched: [Route.Climb] = []
        for climb in route.climbs {
            let coordinate = coordinate(atDistanceMeters: climb.startDistanceMeters, on: route)
            enriched.append(Route.Climb(
                startDistanceMeters: climb.startDistanceMeters,
                endDistanceMeters: climb.endDistanceMeters,
                gainMeters: climb.gainMeters,
                averageGradePercent: climb.averageGradePercent,
                roadName: await roadName(at: coordinate, geocoder: geocoder)
            ))
            await sleepQuietly(600_000_000, context: "enriched")
        }
        return enriched
    }

    private static func roadName(at coordinate: CLLocationCoordinate2D?, geocoder: RoadGeocodingService) async -> String? {
        guard let coordinate else { return nil }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return await geocoder.reverseGeocodeQueued(location)?.thoroughfare
    }

    /// Replace the saved route in the store with its enriched version.
    private func applyEnrichedClimbs(_ enriched: [Route.Climb], to routeID: UUID) {
        guard let idx = routes.firstIndex(where: { $0.id == routeID }) else { return }
        var copy = routes[idx]
        copy.enrichedClimbs = enriched
        routes[idx] = copy
        save()
    }

    /// Find the trackpoint closest to a given cumulative distance along
    /// the route. Linear search — N is small (typically <2000 points)
    /// and this runs once per climb at enrichment time.
    private static func coordinate(atDistanceMeters target: Double, on route: Route) -> CLLocationCoordinate2D? {
        guard !route.trackpoints.isEmpty,
              route.cumulativeDistanceMeters.count == route.trackpoints.count
        else { return nil }
        var bestIdx = 0
        var bestDelta = Double.greatestFiniteMagnitude
        for (i, dist) in route.cumulativeDistanceMeters.enumerated() {
            let delta = abs(dist - target)
            if delta < bestDelta { bestDelta = delta; bestIdx = i }
        }
        let p = route.trackpoints[bestIdx]
        return CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)
    }

    /// Routes for a given sport, newest first. Recognition uses this to
    /// scope its candidate list.
    func routes(for sport: Sport) -> [SavedRoute] {
        routes.filter { $0.sport == sport }.sorted { $0.createdAt > $1.createdAt }
    }

    /// The on-disk library, or nothing when the file is absent. A file that is
    /// present but unreadable (iOS file protection while locked) sets
    /// `loadFailed`, which blocks saves so we never clobber a recoverable
    /// library with an empty one. The bytes read are opened and decoded by
    /// `adoptStoredLibrary`.
    private func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else {
            loadFailed = false
            return
        }
        let data: Data
        do {
            data = try Data(contentsOf: storeURL)
        } catch {
            loadFailed = true
            debugLog("[SavedRouteStore] saved_routes.json present but unreadable: \(error.localizedDescription) — blocking saves until it can be read", level: .warning)
            return
        }
        adoptStoredLibrary(data)
    }

    /// The second half of `load()`: the routes in `data`, opened with the
    /// app's key (sealed, or plain JSON from a build that did not seal the
    /// file) and decoded. While the keychain refuses the key, saves stay
    /// blocked (`loadFailed`) and the read is retried as for file
    /// protection. Bytes that do not open or decode for any other reason
    /// (corrupt / partially written / newer format) are set aside as
    /// `undecodableBackupName` and the library starts empty, so new routes
    /// are kept; if they cannot be set aside, saves stay blocked.
    private func adoptStoredLibrary(_ data: Data) {
        do {
            routes = try JSONFileSeal.app.openJSON([SavedRoute].self, from: data, with: JSONDecoder())
            loadFailed = false
        } catch let error where JSONFileSeal.isKeyLocked(error) {
            loadFailed = true
            debugLog("[SavedRouteStore] saved_routes.json is sealed and the key is locked — blocking saves until it opens: \(error)", level: .warning)
        } catch {
            loadFailed = !Self.setAsideUndecodable(storeURL, reason: error)
        }
    }

    /// Copies a store file that read but did not decode to
    /// `undecodableBackupName` beside it, replacing an older copy. True when
    /// the copy is in place.
    private static func setAsideUndecodable(_ url: URL, reason: Error) -> Bool {
        let backup = url.deletingLastPathComponent().appendingPathComponent(undecodableBackupName)
        let setAside: Void? = attempt("savedRoutes.setAside") {
            if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
            try FileManager.default.copyItem(at: url, to: backup)
        }
        let copied = setAside != nil
        debugLog("[SavedRouteStore] saved_routes.json failed to decode (\(reason.localizedDescription)) — \(copied ? "set aside as \(undecodableBackupName); starting an empty library" : "could not set it aside; blocking saves")", level: .warning)
        return copied
    }

    private func save() {
        // Never overwrite a store file we couldn't read — that would
        // destroy a recoverable library. Try the read again first: the
        // device may have been unlocked since without the notification.
        guard recoverBlockedLoad() else {
            debugLog("[SavedRouteStore] skipping save — the library file still cannot be read; refusing to clobber it", level: .warning)
            return
        }
        // Encoded and written off-main so a 50-route library doesn't stutter
        // the UI thread on every change; the snapshot is the array as it is
        // now, never a mid-mutation list.
        writer.enqueue(routes)
    }
}

// MARK: - LatestWinsFileWriter

/// Writes one JSON file, sealed with the app's key (`JSONFileSeal.app`), on
/// a private serial queue. A new snapshot replaces any still waiting, so
/// writes land in the order they were made and a burst collapses to its last
/// value. A write the locked phone refused (`JSONFileSeal.isKeyLocked`, or
/// `ArchiveAccessFailure.isPermissionDenied`) is held and written again when
/// protected data may be available (`NotificationTokens.protectedDataMayBeAvailable`).
/// Any other failed write is logged and its snapshot waits for the next
/// `enqueue`, which replaces it. Used by the small JSON stores (saved routes,
/// email contacts).
final class LatestWinsFileWriter<Value: Encodable & Sendable>: Sendable {
    /// The snapshot waiting to be written, a count bumped by every new
    /// snapshot, discard and synchronous replace (so a failed write can tell
    /// whether anything superseded it), and whether the waiting snapshot is
    /// held until the phone is unlocked.
    private struct State: Sendable {
        var value: Value?
        var generation = 0
        var heldForUnlock = false

        /// Replaces whatever waits with `value` (nil for nothing).
        mutating func supersede(with value: Value?) {
            self.value = value
            generation += 1
            heldForUnlock = false
        }
    }

    private let url: URL
    private let options: Data.WritingOptions
    private let label: String
    private let queue: DispatchQueue
    private let seal: JSONFileSeal
    private let state = OSAllocatedUnfairLock<State>(initialState: State())
    private let unlockObservers = NotificationTokens()
    private let unlockCenter: NotificationCenter

    /// `seal` and `unlockCenter` let a test fail the seal as it needs and
    /// post the unlock notification itself.
    init(
        url: URL, options: Data.WritingOptions, label: String,
        seal: JSONFileSeal = .app, unlockCenter: NotificationCenter = .default
    ) {
        self.url = url
        self.options = options
        self.label = label
        self.seal = seal
        self.unlockCenter = unlockCenter
        self.queue = DispatchQueue(label: "com.emuqu.\(label).write", qos: .utility)
        unlockObservers.observeProtectedDataMayBeAvailable(on: unlockCenter) { [weak self] in
            self?.retryHeldWrite()
        }
    }

    deinit {
        unlockObservers.removeAll(from: unlockCenter)
    }

    /// Queue `value` to be written, replacing any snapshot not yet written.
    func enqueue(_ value: Value) {
        state.withLock { $0.supersede(with: value) }
        queue.async { [self] in drain() }
    }

    /// Drop anything not yet written, then remove the file once any write in
    /// progress has finished, so a purge that deleted it cannot have it
    /// written back. The removal runs on the writer's serial queue, after any
    /// write already running and before any queued later, so the caller (the
    /// main actor) never waits on a write.
    func discard() {
        state.withLock { $0.supersede(with: nil) }
        queue.async { [self] in removeFile() }
    }

    /// Removes `staleCopy`, then writes `value`, on the writer's queue after
    /// any write running or queued, and waits for the result. True when the
    /// copy is gone and `value` is on disk; the snapshot still waiting, older
    /// than `value`, is then dropped. False when either step failed: the file
    /// keeps what it held (the copy may already be gone).
    func replaceNow(with value: Value, removing staleCopy: URL) -> Bool {
        queue.sync {
            guard Self.removeIfPresent(staleCopy, label: label) else { return false }
            guard case .success = write(value) else { return false }
            state.withLock { $0.supersede(with: nil) }
            return true
        }
    }

    /// Returns once every write and removal already on the writer's queue
    /// has run. The wait lends the caller's priority to the `.utility` queue.
    func waitForQueuedWrites() {
        queue.sync {}
    }

    /// Whether a failed write is held until protected data may be available.
    static func waitsForUnlock(after error: any Error) -> Bool {
        JSONFileSeal.isKeyLocked(error) || ArchiveAccessFailure.isPermissionDenied(error)
    }

    private func removeFile() {
        Self.removeIfPresent(url, label: label)
    }

    /// True when nothing is left at `target`.
    @discardableResult
    private static func removeIfPresent(_ target: URL, label: String) -> Bool {
        guard FileManager.default.fileExists(atPath: target.path) else { return true }
        return attempt("\(label).remove") { try FileManager.default.removeItem(at: target) } != nil
    }

    /// Queues the held snapshot's write again, when one is held for unlock.
    private func retryHeldWrite() {
        let held = state.withLock { state -> Bool in
            defer { state.heldForUnlock = false }
            return state.heldForUnlock && state.value != nil
        }
        guard held else { return }
        queue.async { [self] in drain() }
    }

    private func drain() {
        guard let taken = state.withLock({ state -> (value: Value, generation: Int)? in
            guard let value = state.value else { return nil }
            state.value = nil
            return (value, state.generation)
        }) else { return }
        guard case let .failure(error) = write(taken.value) else { return }
        keepFailed(taken.value, generation: taken.generation, error: error)
    }

    /// Puts a snapshot whose write failed back to wait, unless something
    /// superseded it meanwhile (a discard must not bring purged data back).
    /// It is written again on unlock when the phone refused it, else on the
    /// next `enqueue`.
    private func keepFailed(_ value: Value, generation: Int, error: any Error) {
        let waitsForUnlock = Self.waitsForUnlock(after: error)
        let kept = state.withLock { state -> Bool in
            guard state.generation == generation, state.value == nil else { return false }
            state.value = value
            state.heldForUnlock = waitsForUnlock
            return true
        }
        guard kept else { return }
        if waitsForUnlock {
            debugLog("[\(label)] write refused while locked; held until protected data is available: \(error)", level: .warning)
        } else {
            debugLog("[\(label)] write failed; waiting for the next change: \(error)", level: .error)
        }
    }

    /// Encodes, seals and writes `value`. A seal with no key reachable writes
    /// nothing, so the file keeps what it held and is never written in the
    /// clear.
    private func write(_ value: Value) -> Result<Void, any Error> {
        Result {
            let sealed = try seal.sealJSON(value, with: JSONEncoder())
            try sealed.write(to: url, options: options)
        }
    }
}
