// `@preconcurrency`: CLLocationManager and CLHeading predate Sendable.
@preconcurrency import CoreLocation
import Foundation

/// On-demand "where am I right now?" one-shot fix.
///
/// **Why a one-shot fix:** the app's `RoadGeocodingService` is fed location
/// updates by `WorkoutLocationManager`, which only runs while a workout is
/// recording, and `AmbientLocationService` only caches fixes in the
/// foreground. When neither has a fresh fix, the AI's routing tools and the
/// launch road-context prewarm need a first usable live fix, which this
/// provides; callers geocode it through `RoadGeocodingService` themselves.
///
/// **Permission posture.** Uses whatever authorization the user already
/// granted (When-In-Use suffices). When the user has never been asked, it
/// shows the system prompt and waits for CoreLocation's
/// `locationManagerDidChangeAuthorization` callback carrying the answer; a
/// denial returns `.permissionDenied` so the AI can point the user at
/// Settings. The wait holds no timer: callers bound it with their own ceiling.
@MainActor
enum LocationFinder {
    // MARK: - Detached one-shot path
    //
    // The fix itself is taken off the main actor:
    // `CLLocationUpdate.liveUpdates()` (iOS 17+) is an async sequence that
    // needs no runloop on the caller. The authorization probe and prompt are
    // NOT main-actor free: they use the manager created on the main actor,
    // whose run loop receives its delegate callbacks, so they hop there
    // (`locationAuthorizationStatus()`, `requestWhenInUseAuthorization()`). That is safe for today's callers,
    // which all `await` from a task, and would deadlock a caller that blocked
    // the main thread on a semaphore waiting for this.

    /// A raw one-shot `CLLocation`, for callers that feed it into their own
    /// geocoding (the launch prewarm of `RoadGeocodingService`, the
    /// assistant's cold routing fix).
    nonisolated static func detachedFirstUsableLocation(timeoutSec: TimeInterval = 30) async throws -> CLLocation {
        try await ensureAuthorization()
        return try await firstUsableLocation(timeoutSec: timeoutSec)
    }

    nonisolated private static func ensureAuthorization() async throws {
        switch await locationAuthorizationStatus() {
        case .authorizedWhenInUse, .authorizedAlways:
            break
        case .denied, .restricted:
            throw LookupError.permissionDenied
        case .notDetermined:
            try await promptForAuthorization()
        @unknown default:
            throw LookupError.permissionDenied
        }
        guard CLLocationManager.locationServicesEnabled() else {
            throw LookupError.locationServicesDisabled
        }
    }

    /// Trigger the iOS prompt and wait for the user's answer. Allow →
    /// proceed. Don't Allow → permissionDenied.
    nonisolated private static func promptForAuthorization() async throws {
        let status = await requestWhenInUseAuthorization()
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            throw LookupError.permissionDenied
        }
    }

    /// Answers waiting on the retained manager's delegate. Main actor: the
    /// manager is created on main, so CoreLocation delivers its callbacks there.
    private static let authorizationWaiter = LocationAuthorizationWaiter()

    /// The manager that asked for permission. Kept for the life of the
    /// process: releasing the manager that raised the system prompt dismisses
    /// the prompt. Also the one the status is read from.
    private static var authorizationManager: CLLocationManager?

    /// The retained manager, created on first use with the waiter as its
    /// delegate. Created on the main actor: Core Location calls the delegate
    /// on the run loop of the thread that created the manager, and the main
    /// thread has one (`CLLocationManager` docs).
    private static func mainThreadManager() -> CLLocationManager {
        if let manager = authorizationManager { return manager }
        let manager = CLLocationManager()
        manager.delegate = authorizationWaiter
        authorizationManager = manager
        return manager
    }

    /// The current authorization status, read on the main actor. The
    /// assistant also reads it after its own ceiling to say whether the
    /// system prompt is still waiting for an answer.
    static func locationAuthorizationStatus() -> CLAuthorizationStatus {
        mainThreadManager().authorizationStatus
    }

    /// Asks for When-In-Use access and returns the user's answer (the current
    /// status at once when they were asked before). Registers a waiter, then
    /// shows the prompt. Both run on the main actor, where the delegate
    /// callback lands, so no answer can slip between them. The one place the
    /// app asks for location access outside a workout.
    static func requestWhenInUseAuthorization() async -> CLAuthorizationStatus {
        let manager = mainThreadManager()
        return await authorizationWaiter.awaitAnswer(currentStatus: manager.authorizationStatus) {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// First-fix latency. The 30 s budget is long enough
    /// that a "took 18 s" cold-start can hide behind "didn't time out, must be
    /// fine." Time-stamping the entry + return makes the actual
    /// fix-acquisition cost visible.
    nonisolated private static func firstUsableLocation(timeoutSec: TimeInterval) async throws -> CLLocation {
        let fixStartedAt = Date()
        let result: CLLocation
        do {
            result = try await raceFirstFix(timeoutSec: timeoutSec)
        } catch {
            debugLog("[GeocodingLatency] firstUsableLocation FAILED in \(String(format: "%.3f", Date().timeIntervalSince(fixStartedAt)))s: \(error)", level: .warning)
            throw error
        }
        debugLog("[GeocodingLatency] firstUsableLocation in \(String(format: "%.3f", Date().timeIntervalSince(fixStartedAt)))s — accuracy=\(String(format: "%.1f", result.horizontalAccuracy))m", level: .info)
        return result
    }

    /// The live-updates stream against a timeout sleeper; first child to
    /// finish wins and the rest are cancelled.
    ///
    /// The richer `authorizationDenied` / `locationUnavailable` diagnostic
    /// flags are iOS 18+. We rely on the pre-flight authorization probe to
    /// catch denial up front; if the user revokes permission mid-stream the
    /// underlying API will either error or stop yielding, hitting our
    /// timeout — adequate without a hot-loop `#available` guard.
    nonisolated private static func raceFirstFix(timeoutSec: TimeInterval) async throws -> CLLocation {
        try await withThrowingTaskGroup(of: CLLocation.self) { group in
            group.addTask { try await firstUsableLiveFix() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSec * 1_000_000_000))
                throw LookupError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw LookupError.noFix
            }
            return first
        }
    }

    /// Accuracy (m) above which a live update is too coarse to call a fix:
    /// a cell-tower estimate, not a position on a street.
    nonisolated static let maxUsableAccuracyMeters: CLLocationAccuracy = 200
    /// Age (s) above which a live update is a cached fix, not where the user
    /// is now.
    nonisolated static let maxUsableAgeSeconds: TimeInterval = 60

    /// The first live update with a valid accuracy no coarser than
    /// `maxUsableAccuracyMeters` that is no older than `maxUsableAgeSeconds`.
    /// A negative accuracy means CoreLocation has no real fix yet.
    nonisolated private static func firstUsableLiveFix() async throws -> CLLocation {
        for try await update in CLLocationUpdate.liveUpdates() {
            try Task.checkCancellation()
            guard let loc = update.location, isUsable(loc) else { continue }
            return loc
        }
        throw LookupError.noFix
    }

    nonisolated private static func isUsable(_ loc: CLLocation) -> Bool {
        loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= maxUsableAccuracyMeters
            && -loc.timestamp.timeIntervalSinceNow <= maxUsableAgeSeconds
    }

    enum LookupError: Error, Sendable {
        case permissionDenied
        case locationServicesDisabled
        case timeout
        case noFix
    }
}

/// Waits for the user's answer to the location permission prompt.
///
/// CLLocationManagerDelegate.h: `locationManagerDidChangeAuthorization` is
/// "Invoked when either the authorizationStatus or accuracyAuthorization
/// properties change". Callbacks that keep `.notDetermined` (manager creation,
/// accuracy changes) are ignored; the first one with an answer resumes every
/// waiter once and clears the list. All state lives on the main actor.
@MainActor
final class LocationAuthorizationWaiter: NSObject, CLLocationManagerDelegate {
    private var waiters: [CheckedContinuation<CLAuthorizationStatus, Never>] = []

    /// Number of callers still waiting for an answer.
    var pendingCount: Int { waiters.count }

    /// Returns `currentStatus` at once when it is already an answer;
    /// otherwise registers a waiter, runs `request`, and suspends until
    /// `receive(_:)` delivers an answer.
    func awaitAnswer(
        currentStatus: CLAuthorizationStatus,
        request: () -> Void
    ) async -> CLAuthorizationStatus {
        guard currentStatus == .notDetermined else { return currentStatus }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
            request()
        }
    }

    /// Resumes every waiter with `status` when it is an answer.
    func receive(_ status: CLAuthorizationStatus) {
        guard status != .notDetermined, !waiters.isEmpty else { return }
        let answered = waiters
        waiters.removeAll()
        debugLog("[LocationFinder] authorization answered (\(status.rawValue)) — resuming \(answered.count) waiter(s)", level: .info)
        answered.forEach { $0.resume(returning: status) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.receive(status) }
    }
}
