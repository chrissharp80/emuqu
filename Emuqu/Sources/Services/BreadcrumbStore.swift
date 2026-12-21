import CoreLocation
import Foundation

// MARK: - Model
//
// Get Me Back mode. The user engages this at the trailhead
// (or anywhere they want a "drop a pin and lead me back" anchor); the
// app then drops a fix every ~30 s OR ~25 m of movement. The full trail
// is persisted to disk on every fix so a crash, low battery shutoff, or
// a kill-then-relaunch days later doesn't lose where they came from.
//
// **Design intent.** This is offline-first by design. Nothing in the
// model or the store talks to the network. Reverse-geocoding the origin
// to a human-readable address is a *bonus* layer on top, not a
// dependency. If the user is in the woods with no signal, the
// breadcrumb data is enough to lead them back via the compass arrow in
// `GetMeBackView` — the AI commentary layer is purely optional.
//
// **Liability note.** Marketing this as a safety feature creates
// reliance, which is why the model carries `accuracyMeters` per fix and
// the UI is honest about when accuracy is poor (see `GetMeBackView`).
// Users should never see false confidence projected from a fuzzy fix.

/// One captured GPS fix in a `BreadcrumbTrail`.
struct BreadcrumbFix: Codable, Equatable, Sendable {
    /// Wall-clock time the fix was captured.
    let timestamp: Date
    /// Latitude in degrees, WGS84.
    let latitude: Double
    /// Longitude in degrees, WGS84.
    let longitude: Double
    /// Horizontal accuracy from CLLocation, in meters. Higher numbers
    /// mean less certain. Surfaced in the UI so we never project false
    /// confidence in the arrow direction.
    let horizontalAccuracyMeters: Double
    /// Altitude in meters above sea level, when the fix had one.
    let altitudeMeters: Double?
    /// True-north course in degrees at the moment of the fix, when
    /// moving. nil when stationary.
    let courseDegrees: Double?
    /// Speed in m/s at the moment of the fix.
    let speedMS: Double?

    /// Convenience initializer from a `CLLocation`.
    init(from loc: CLLocation) {
        timestamp = loc.timestamp
        latitude = loc.coordinate.latitude
        longitude = loc.coordinate.longitude
        horizontalAccuracyMeters = loc.horizontalAccuracy
        altitudeMeters = loc.verticalAccuracy >= 0 ? loc.altitude : nil
        courseDegrees = loc.course >= 0 ? loc.course : nil
        speedMS = loc.speed >= 0 ? loc.speed : nil
    }

    /// 2D coordinate convenience for distance / bearing math.
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// CLLocation reconstruction for distance math against another fix.
    var asCLLocation: CLLocation {
        CLLocation(
            coordinate: coordinate,
            altitude: altitudeMeters ?? 0,
            horizontalAccuracy: horizontalAccuracyMeters,
            verticalAccuracy: altitudeMeters == nil ? -1 : 5,
            course: courseDegrees ?? -1,
            speed: speedMS ?? -1,
            timestamp: timestamp
        )
    }
}

/// One Get-Me-Back trail. Contains the start time, the origin fix
/// (the "lead me back HERE" anchor), and the full ordered list of
/// subsequent fixes captured as the user moves away.
struct BreadcrumbTrail: Codable, Equatable, Sendable {
    /// When the user engaged the mode. Distinct from the first fix's
    /// timestamp — there can be 5–60 s of GPS warm-up before the first
    /// fix lands.
    let startedAt: Date
    /// Origin fix — the place we'll lead the user back to. Set when the
    /// first fix arrives after engagement. nil until then.
    var origin: BreadcrumbFix?
    /// Every fix captured since engagement, in chronological order.
    /// Origin is also the first element; we keep it duplicated on
    /// `origin` for cheap access without an array bounds check.
    var fixes: [BreadcrumbFix]
    /// Optional user label ("Cedar Falls hike", "Section A
    /// trailhead"). Helps the AI give a friendlier confirmation: "I'll
    /// lead you back to Cedar Falls trailhead."
    var label: String?
    /// Resolved street + locality of the origin, from
    /// `RoadGeocodingService` when connectivity allows. Cached so we
    /// don't re-geocode the same point. Optional — never blocking.
    var resolvedOriginLabel: String?
    /// True for a finished workout's track filed by the recorder, not a
    /// Get Me Back trail the user engaged. Nil on trails stored before the
    /// field existed. The archive cap evicts these first.
    var isWorkoutTrack: Bool?
    /// The workout session a workout track was filed from, so deleting that
    /// workout forever removes it (`BreadcrumbStore.removeTrails(ofSession:)`).
    /// Nil on a Get Me Back trail and on workout tracks stored before the
    /// field existed, which no delete can match.
    var sessionId: UUID?

    /// Total straight-line distance from the most recent fix to the
    /// origin. Returns nil if either piece is missing.
    func crowFlyDistanceFromTipToOriginMeters() -> Double? {
        guard let origin, let last = fixes.last else { return nil }
        return last.asCLLocation.distance(from: origin.asCLLocation)
    }

    /// Distance accumulated walking the trail end-to-end (tip → origin
    /// reversed). Useful for "you walked 4.2 km out — same to come back
    /// if you retrace."
    func walkedTrailLengthMeters() -> Double {
        guard fixes.count >= 2 else { return 0 }
        var total: Double = 0
        for i in 1 ..< fixes.count {
            total += fixes[i].asCLLocation.distance(from: fixes[i - 1].asCLLocation)
        }
        return total
    }
}

// MARK: - Persistence
//
// Pattern mirrors `ConversationStore` — App Group container for
// availability across extensions, atomic write to dodge half-written
// files on crash, file-protection level set so the file is readable as
// long as the device has been unlocked once since boot, so recording
// carries on while the phone is locked in a pocket.
//
// Multi-trail history. There is:
//   - One **active** trail at `Breadcrumbs/active.json` (engaged via
//     Get Me Back mode). Written on every fix so a crash doesn't lose
//     it.
//   - A list of **archived** trails at `Breadcrumbs/archive.json`.
//     The "Clear" button on `GetMeBackView` archives the active trail
//     instead of deleting it (the AI can read where each prior
//     trail started). The sleep-session prompt offers
//     true delete via `clear()`.
//   - Auto-imported **workout** trails are appended to the archive
//     when a workout finishes (see `WorkoutRecorder.finalizeSession`),
//     labeled "from <sport> on <date>" so the user can say "lead me
//     back to where I parked for yesterday's run" without having to
//     have engaged Get Me Back beforehand.

/// What reading the active trail file found.
enum ActiveTrailRead {
    /// No active trail file: no Get Me Back trail is engaged.
    case none
    /// The engaged trail.
    case trail(BreadcrumbTrail)
    /// The file is there but cannot be read or opened yet (the phone has not
    /// been unlocked since it started, or the disk is full); it may be intact
    /// and reads later (`ArchiveAccessFailure.mayClear`).
    case unreadableForNow(any Error)
    /// The file is there and never reads (corrupt, undecodable, or sealed
    /// with a key this install cannot open). It is set aside before the next
    /// write so its bytes are kept.
    case unreadable(any Error)

    /// What Flo is told while the active trail cannot be read yet.
    static let unlockToContinueDetail = "Unlock your phone to continue your trail: the active Get Me Back trail is kept on the phone but cannot be read until it has been unlocked once since it started"

    /// The trail, when the read found one.
    var trail: BreadcrumbTrail? {
        guard case let .trail(trail) = self else { return nil }
        return trail
    }
}

final class BreadcrumbStore: @unchecked Sendable {
    static let shared = BreadcrumbStore()

    /// What the last read of the active file means for the next write.
    /// Touched only on `queue`.
    private enum ActiveFileHold {
        /// Writes go ahead.
        case none
        /// The file could not be read yet: writes and archiving are skipped
        /// so a trail that may be intact is not replaced.
        case untilReadable
        /// The file never reads: it is moved to `undecodableActiveURL`
        /// before the next write replaces it.
        case setAsideBeforeWrite
    }

    private let activeURL: URL
    private let archiveURL: URL
    private let seal: JSONFileSeal
    private var activeFileHold: ActiveFileHold = .none
    private let queue = DispatchQueue(
        label: "com.chrissharp.flowrecovery.breadcrumbstore",
        qos: .utility
    )
    /// Cap on archived trails kept on disk. Older ones are evicted on
    /// `archive(...)` calls. Tens of trails fit easily in ~5 MB; the
    /// cap prevents an indefinite-use device from accumulating
    /// hundreds of stale "Saturday hike" trails forever.
    static let archiveRetentionLimit = 50

    private init() {
        let fm = FileManager.default
        let baseURL = Self.storageDirectory(fm)
        _ = attempt("BreadcrumbStore.create") { try fm.createDirectory(at: baseURL, withIntermediateDirectories: true) }
        activeURL = baseURL.appendingPathComponent("active.json")
        archiveURL = baseURL.appendingPathComponent("archive.json")
        seal = .app
        Self.migrateLegacyTrailIfNeeded(in: baseURL, to: activeURL)
    }

    /// App group if available (shared with the app's extensions; deleted with
    /// the app like the rest of its data), else Documents, else the temporary
    /// directory.
    private static func storageDirectory(_ fm: FileManager) -> URL {
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupIdentifier) {
            return group.appendingPathComponent("Breadcrumbs", isDirectory: true)
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            return docs.appendingPathComponent("Breadcrumbs", isDirectory: true)
        }
        return fm.temporaryDirectory.appendingPathComponent("Breadcrumbs", isDirectory: true)
    }

    /// One-shot migration from the v1 single-file layout
    /// (`trail.json`). If the legacy file is present and `active.json` isn't,
    /// move it, so an engaged trail in the v1 layout is not lost.
    private static func migrateLegacyTrailIfNeeded(in baseURL: URL, to activeURL: URL) {
        let fm = FileManager.default
        let legacyURL = baseURL.appendingPathComponent("trail.json")
        if fm.fileExists(atPath: legacyURL.path), !fm.fileExists(atPath: activeURL.path) {
            _ = attempt("BreadcrumbStore.move") { try fm.moveItem(at: legacyURL, to: activeURL) }
        }
    }

    /// Test seam: a store rooted at a custom URL, for unit tests. `fileURL`
    /// is the active trail; the archive is `archive.json` beside it. `seal`
    /// lets a test fail opening as a locked keychain does.
    init(fileURL: URL, seal: JSONFileSeal = .app) {
        self.activeURL = fileURL
        self.archiveURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent("archive.json")
        self.seal = seal
        let parent = fileURL.deletingLastPathComponent()
        _ = attempt("BreadcrumbStore.create") { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
    }

    // MARK: Active trail

    /// Read the active (in-progress) trail off disk, opened with the store's
    /// seal (sealed, or plain JSON from a build that did not seal it). A file
    /// that cannot be read or opened is split by `ArchiveAccessFailure.mayClear`
    /// into for-now and for-good, logged, and held from being written over
    /// (`ActiveFileHold`).
    func readActive() -> ActiveTrailRead {
        queue.sync {
            let read = Self.readActiveFile(activeURL, seal: seal)
            activeFileHold = Self.hold(after: read)
            return read
        }
    }

    /// Reads and opens the active file. Runs on `queue`.
    private static func readActiveFile(_ url: URL, seal: JSONFileSeal) -> ActiveTrailRead {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return .trail(try seal.openJSON(BreadcrumbTrail.self, from: Data(contentsOf: url), with: decoder))
        } catch {
            let forNow = ArchiveAccessFailure.mayClear(error)
            debugLog("[BreadcrumbStore] active trail present but \(forNow ? "not readable yet" : "unreadable"): \(error)", level: .error)
            return forNow ? .unreadableForNow(error) : .unreadable(error)
        }
    }

    /// The write hold a read leaves behind.
    private static func hold(after read: ActiveTrailRead) -> ActiveFileHold {
        switch read {
        case .none, .trail: .none
        case .unreadableForNow: .untilReadable
        case .unreadable: .setAsideBeforeWrite
        }
    }

    /// Where an active file that never reads is kept, beside it.
    private var undecodableActiveURL: URL {
        activeURL.deletingLastPathComponent().appendingPathComponent("active.undecodable.json")
    }

    /// The file's bytes. Nil when it is absent (normal) or present but
    /// unreadable (before the first unlock, or an I/O error), which is logged.
    private static func contentsIfPresent(_ url: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            debugLog("[BreadcrumbStore] \(url.lastPathComponent) present but unreadable: \(error)", level: .error)
            return nil
        }
    }

    /// Atomic write of the active trail, sealed with the app's key. Called
    /// on every fix because we promised the user the trail survives a crash
    /// mid-hike. File-protection level set to
    /// `.completeUntilFirstUserAuthentication` so the recorder can
    /// keep writing while the phone is locked and in the pocket. A seal with
    /// no key reachable writes nothing (logged): the file keeps the previous
    /// fix's trail and the next fix writes again. Nothing is written while
    /// the last read could not open the file yet; a file that never reads is
    /// set aside first (`ActiveFileHold`).
    func save(_ trail: BreadcrumbTrail) {
        queue.async { [self] in
            guard releaseActiveFileForWrite() else { return }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            guard let data = attempt("breadcrumbs.active.seal", { try seal.sealJSON(trail, with: encoder) }) else { return }
            Self.ensureParentDirectory(of: activeURL)
            attempt("breadcrumbs.active.write") {
                try data.write(
                    to: activeURL,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
            }
        }
    }

    /// "Clear" semantics from the GetMeBackView toolbar — moves the
    /// active trail into the archive (instead of throwing it away).
    /// The AI can still say where it started. The active file is removed
    /// only once the archive write succeeded; when the archive could not be
    /// read or written, the trail stays where it is rather than being lost.
    ///
    /// The trail archived is the fuller of the one on disk and `live`, the
    /// recorder's own copy of the same trail: a save that failed (no key
    /// reachable, a full disk) leaves the file behind the recorder, and the
    /// recorder drops its copy once the file is gone, so archiving the file
    /// alone would lose the fixes after that save.
    ///
    /// Nothing is archived or removed while the file cannot be read yet; a
    /// file that never reads is set aside rather than removed.
    func archiveActive(live: BreadcrumbTrail? = nil) {
        let read = readActive()
        if case .unreadableForNow = read { return }
        guard let active = Self.fuller(read.trail, live) else { return }
        queue.async { [self] in
            guard Self.appendToArchive(active, at: archiveURL, seal: seal) else {
                debugLog("[BreadcrumbStore] archiving the active trail failed; keeping it as the active trail", level: .error)
                return
            }
            guard releaseActiveFileForWrite() else { return }
            Self.removeIfPresent(activeURL)
        }
    }

    /// Whether the active file may be written over or removed now, setting
    /// aside one that never reads first. False (logged) while the last read
    /// could not open it yet, or when setting it aside failed. Runs on `queue`.
    private func releaseActiveFileForWrite() -> Bool {
        switch activeFileHold {
        case .none:
            return true
        case .untilReadable:
            debugLog("[BreadcrumbStore] active trail not readable yet; leaving it as it is", level: .warning)
            return false
        case .setAsideBeforeWrite:
            guard Self.moveAside(activeURL, to: undecodableActiveURL) else { return false }
            activeFileHold = .none
            return true
        }
    }

    /// Moves `url` to `destination`, replacing an earlier copy kept there.
    /// True when `url` is gone. Runs on `queue`.
    private static func moveAside(_ url: URL, to destination: URL) -> Bool {
        guard removeIfPresent(destination) else { return false }
        let moved = attempt("BreadcrumbStore.setAside") { try FileManager.default.moveItem(at: url, to: destination) } != nil
        if moved { debugLog("[BreadcrumbStore] unreadable active trail kept as \(destination.lastPathComponent)", level: .warning) }
        return moved
    }

    /// Permanent delete of the active trail. Used by the sleep-prompt
    /// "Discard" path where the user explicitly chooses to drop the
    /// data, not just file it away, and by Delete All My Data. Runs behind
    /// any queued write, so a fix saved just before is removed too. True when
    /// no active trail is left; false (logged) when the file is still there.
    /// A removed file lifts any write hold the last read left.
    @discardableResult
    func clear() -> Bool {
        queue.sync {
            guard Self.removeIfPresent(activeURL) else { return false }
            activeFileHold = .none
            return true
        }
    }

    /// Cheap "is there an active trail" check without deserialising the
    /// whole thing. Used by the dashboard entry point to know whether
    /// to show "Engage Get Me Back" or "Trail active — open."
    func hasActiveTrail() -> Bool {
        queue.sync {
            FileManager.default.fileExists(atPath: activeURL.path)
        }
    }

    /// Whether an archive file is on disk, readable or not. Queued behind
    /// pending writes and erases, so a check after `eraseArchive()` sees it.
    func hasArchiveFile() -> Bool {
        queue.sync {
            FileManager.default.fileExists(atPath: archiveURL.path)
        }
    }

    // MARK: Archive (history of completed trails)

    /// All archived trails, newest first. Cheap read — the file is
    /// JSON of at most a few hundred KB even with the retention cap. Reads
    /// through `decodeArchive`, so a present-but-unreadable archive is logged
    /// and, for a reader, shows as no trails.
    func loadArchive() -> [BreadcrumbTrail] {
        queue.sync {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return Self.decodeArchive(at: archiveURL, using: decoder, seal: seal) ?? []
        }
    }

    /// Existing trails, or nil when the file is present but unreadable.
    ///
    /// If the caller used `(try? decode) ?? []`, the consequence
    /// would not be a failed read: the empty array falls through to the
    /// insert-and-write below, so ONE unreadable byte silently replaces the
    /// user's entire trail archive with a single trail. `SavedRouteStore`
    /// already refuses to write over a file it could not parse; nil here makes
    /// the caller do the same, leaving the corrupt file intact for recovery.
    ///
    /// The same holds for a file that is present and cannot be read or
    /// opened at all — before the first unlock (file protection or the key),
    /// or an I/O error: it is not an empty archive.
    private static func decodeArchive(at url: URL, using decoder: JSONDecoder, seal: JSONFileSeal) -> [BreadcrumbTrail]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = contentsIfPresent(url) else { return nil }
        do {
            return try seal.openJSON([BreadcrumbTrail].self, from: data, with: decoder)
        } catch {
            debugLog("[BreadcrumbStore] archive present but failed to open or decode — refusing to overwrite it: \(error)", level: .error)
            return nil
        }
    }

    /// `live` when it is the same trail as `stored` (same start) with more
    /// fixes, or there is no stored one; `stored` otherwise. A `live` trail
    /// of another start is not the one on disk and is not archived here.
    static func fuller(_ stored: BreadcrumbTrail?, _ live: BreadcrumbTrail?) -> BreadcrumbTrail? {
        guard let live, live.startedAt == stored?.startedAt ?? live.startedAt else { return stored }
        return live.fixes.count > (stored?.fixes.count ?? -1) ? live : stored
    }

    func archive(_ trail: BreadcrumbTrail) {
        queue.async { [archiveURL, seal] in
            Self.appendToArchive(trail, at: archiveURL, seal: seal)
        }
    }

    /// Insert `trail` at the front of the archive and write it back, sealed
    /// with the app's key. False when nothing was written: the archive is
    /// present but unreadable (left intact, see `decodeArchive`), or
    /// encoding, sealing (no key reachable) or the write failed. Runs on
    /// `queue`.
    @discardableResult
    private static func appendToArchive(_ trail: BreadcrumbTrail, at archiveURL: URL, seal: JSONFileSeal) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let existing = decodeArchive(at: archiveURL, using: decoder, seal: seal) else { return false }
        // Newest-first ordering so callers don't have to re-sort.
        return writeArchive(capped([trail] + existing), to: archiveURL, seal: seal)
    }

    /// Remove every archived trail filed from the workout `sessionId`, when
    /// that workout is deleted forever. Runs behind any queued write. True
    /// when none is left: removed, or there was none. False (logged) when the
    /// archive is present but unreadable, or the rewrite failed; it is then
    /// left as it was. Workout tracks stored before trails carried a session
    /// id (`BreadcrumbTrail.sessionId`) cannot be matched and stay.
    func removeTrails(ofSession sessionId: UUID) -> Bool {
        queue.sync {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let existing = Self.decodeArchive(at: archiveURL, using: decoder, seal: seal) else { return false }
            let kept = existing.filter { $0.sessionId != sessionId }
            guard kept.count != existing.count else { return true }
            return Self.writeArchive(kept, to: archiveURL, seal: seal)
        }
    }

    /// Write `trails` as the archive, sealed with the app's key, creating its
    /// folder if a purge removed it. False (logged) when encoding, sealing
    /// (no key reachable) or the write failed. Runs on `queue`.
    private static func writeArchive(_ trails: [BreadcrumbTrail], to archiveURL: URL, seal: JSONFileSeal) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = attempt("breadcrumbs.archive.seal", { try seal.sealJSON(trails, with: encoder) }) else { return false }
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        ensureParentDirectory(of: archiveURL)
        return attempt("breadcrumbs.archive.write") { try data.write(to: archiveURL, options: options) } != nil
    }

    /// Trim a newest-first list to `archiveRetentionLimit`, evicting the
    /// oldest workout track first so workouts cannot push out the trails
    /// the user engaged; the oldest trail of any kind goes once no workout
    /// track is left.
    static func capped(_ trails: [BreadcrumbTrail]) -> [BreadcrumbTrail] {
        var kept = trails
        while kept.count > archiveRetentionLimit {
            kept.remove(at: kept.lastIndex { $0.isWorkoutTrack == true } ?? kept.count - 1)
        }
        return kept
    }

    /// Delete All My Data sweeps the `Breadcrumbs` directory away while the
    /// app keeps running; without recreating it, every write after the purge
    /// failed until the next launch and an engaged trail was not crash-safe.
    private static func ensureParentDirectory(of url: URL) {
        let parent = url.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: parent.path) else { return }
        _ = attempt("BreadcrumbStore.create") { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
    }

    /// Erase the entire archive of past trails, for Delete All My Data
    /// (`DataPurgeService`), its only caller. Does not touch the active trail
    /// (`clear` does). Runs behind any queued write, so a trail filed just
    /// before is erased too. True when no archive is left; false (logged)
    /// when the file is still there.
    @discardableResult
    func eraseArchive() -> Bool {
        queue.sync { Self.removeIfPresent(archiveURL) }
    }

    /// Removes `url` and checks it is gone. A file that is not there is
    /// already removed; one still there afterwards is logged as an error.
    /// Runs on `queue`.
    @discardableResult
    private static func removeIfPresent(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        do {
            try fm.removeItem(at: url)
        } catch {
            debugLog("[BreadcrumbStore] \(url.lastPathComponent) could not be removed: \(error)", level: .error)
        }
        return !fm.fileExists(atPath: url.path)
    }
}
