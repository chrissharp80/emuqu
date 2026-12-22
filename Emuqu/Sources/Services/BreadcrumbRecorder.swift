import Combine
// `@preconcurrency`: CLLocationManager and CLHeading predate Sendable.
@preconcurrency import CoreLocation
import Foundation

// MARK: - BreadcrumbRecorder
//
// Engaged-only background-tolerant location recorder for "Get Me Back"
// mode. Distinct from `WorkoutLocationManager` (which is high-accuracy,
// every-fix-forwarded, used only during an active workout) because:
//
//  - This runs while NO workout is active.
//  - It uses lower accuracy + larger distance filter to save battery
//    over hours of background recording.
//  - Every fix is persisted via `BreadcrumbStore.save(_:)` so a crash
//    or a kill-then-relaunch days later doesn't lose the trail.
//
// **Throttling.** A new fix is committed to the trail when EITHER:
//   - 30 s have elapsed since the last commit, OR
//   - the user has moved 25 m from the last commit.
// Whichever fires first. Below those thresholds, fixes are dropped to
// keep the trail file small and the radio quiet.
//
// **Heading.** Subscribes to `startUpdatingHeading()` so the
// `GetMeBackView` compass arrow can rotate based on the user's actual
// device orientation (magnetic compass) — distinct from GPS course,
// which is meaningless when stationary. The published heading is the
// raw `CLHeading` value; the view does the bearing math.
//
// **Authorization.** Requests "When In Use" only. The app does NOT
// request "Always" — the breadcrumb mode is engaged when the user is
// actively using the phone OR has it in their pocket with the screen
// off (iOS allows continued background updates with `When In Use` IFF
// `allowsBackgroundLocationUpdates = true` AND a `location` background
// mode is declared, both of which are already in place for the workout
// recorder).

@Observable

@MainActor
final class BreadcrumbRecorder: NSObject {
    // MARK: Published state

    /// Latest CLLocation fix from the recorder. Used by `GetMeBackView`
    /// to compute distance + bearing in real time.
    private(set) var latestLocation: CLLocation?
    /// Latest CLHeading from the magnetic compass. Drives the arrow
    /// rotation in the UI. Updates ~10 Hz when active, much faster than
    /// the throttled location commits.
    private(set) var latestHeading: CLHeading?
    /// Current trail (mirror of the breadcrumb store's content with
    /// every committed fix). nil when no mode is engaged.
    private(set) var activeTrail: BreadcrumbTrail?
    /// Whether `engage()` has been called and recording is running.
    private(set) var isEngaged: Bool = false
    /// Authorization status surfaced for UI gating ("you need to allow
    /// location for this to work").
    private(set) var authorizationStatus: CLAuthorizationStatus
    /// True while the active trail file is on disk but cannot be read yet
    /// (the phone has not been unlocked since it started). `engage()` refuses
    /// meanwhile so it cannot write an empty trail over it; the read is
    /// retried when protected data may be available.
    private(set) var isWaitingForTrailUnlock = false

    // MARK: Private

    private let manager = CLLocationManager()
    /// Movement threshold below which a new fix is NOT committed (the
    /// time gate may still commit).
    private static let movementCommitMeters: Double = 25
    /// Time threshold above which a fix IS committed even with little
    /// movement. Keeps the trail "alive" while the user takes a
    /// breather.
    private static let timeCommitSeconds: TimeInterval = 30
    /// Last fix we actually wrote to the trail. Distinct from the most
    /// recent CLLocation we received, because most fixes get dropped
    /// by the throttle.
    private var lastCommittedFix: BreadcrumbFix?
    /// Set when `engage()` had to ask for location access first; the grant
    /// in `applyAuthorization` then finishes the engage with this label.
    @ObservationIgnored private var pendingEngage: (label: String?, requested: Bool) = (nil, false)
    /// A restored trail whose last activity is older than this is left on
    /// disk without restarting location: it was abandoned, not interrupted.
    private static let resumeWindowSeconds: TimeInterval = 12 * 60 * 60

    /// The trail store and the ambient location cache, resolved on use.
    private let services: BreadcrumbServices
    /// Where the protected-data notifications that retry the trail read are
    /// observed; a test posts them on its own center.
    private let unlockCenter: NotificationCenter
    private let unlockObservers = NotificationTokens()

    init(services: BreadcrumbServices, unlockCenter: NotificationCenter = .default) {
        self.services = services
        self.unlockCenter = unlockCenter
        authorizationStatus = manager.authorizationStatus
        super.init()
        configureLocationManager()
        // Restore prior trail (if any) so the user can pick up where
        // they left off across an app kill / day rollover, and keep
        // recording it when the kill interrupted a recent one.
        applyActiveRead(services.breadcrumbStore.readActive())
    }

    deinit {
        unlockObservers.removeAll(from: unlockCenter)
    }

    /// Takes what the active-trail read found: a trail is restored (and
    /// resumed when recent), a file not readable yet waits for an unlock.
    private func applyActiveRead(_ read: ActiveTrailRead) {
        if case .unreadableForNow = read {
            waitForTrailUnlock()
            return
        }
        stopWaitingForTrailUnlock()
        activeTrail = read.trail
        if let trail = activeTrail, Date().timeIntervalSince(Self.lastActivity(of: trail)) < Self.resumeWindowSeconds {
            resume()
        }
    }

    /// Observes protected data becoming available to read the trail again.
    private func waitForTrailUnlock() {
        guard !isWaitingForTrailUnlock else { return }
        isWaitingForTrailUnlock = true
        unlockObservers.observeProtectedDataMayBeAvailable(on: unlockCenter) { [weak self] in
            Task { @MainActor in self?.retryActiveRead() }
        }
    }

    private func stopWaitingForTrailUnlock() {
        guard isWaitingForTrailUnlock else { return }
        isWaitingForTrailUnlock = false
        unlockObservers.removeAll(from: unlockCenter)
    }

    /// Reads the active trail again once the phone may be unlocked.
    private func retryActiveRead() {
        guard isWaitingForTrailUnlock else { return }
        applyActiveRead(services.breadcrumbStore.readActive())
    }

    private func configureLocationManager() {
        manager.delegate = self
        // Lower accuracy than the workout recorder — we don't need
        // 5m precision for "lead me back", and the battery savings on
        // a 6-hour hike are real (~30% less radio time).
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        // distanceFilter set in addition to the time-based throttle.
        // 10m below our 25m commit threshold gives the throttle some
        // breathing room while still rate-limiting the delegate noise.
        manager.distanceFilter = 10
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    private static func lastActivity(of trail: BreadcrumbTrail) -> Date {
        trail.fixes.last?.timestamp ?? trail.startedAt
    }

    // MARK: - Public control

    /// What `engage(label:)` did.
    enum EngageOutcome: Equatable {
        /// A fresh trail is recording.
        case engaged
        /// Location access was asked for; the grant finishes the engage.
        case awaitingLocationPermission
        /// Location access is refused; nothing started.
        case locationNotAllowed
        /// The trail on disk cannot be read until the phone is unlocked;
        /// nothing started and the file is left as it is.
        case trailNotReadableYet
    }

    @discardableResult
    func engage(label: String? = nil) -> EngageOutcome {
        guard !isWaitingForTrailUnlock else { return .trailNotReadableYet }
        let status = manager.authorizationStatus
        if status == .notDetermined {
            pendingEngage = (label, true)
            manager.requestWhenInUseAuthorization()
            return .awaitingLocationPermission
        }
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return .locationNotAllowed }
        startFreshTrail(label: label)
        return .engaged
    }

    private func startFreshTrail(label: String?) {
        // Fresh trail — origin will be set when the first fix arrives.
        let trail = BreadcrumbTrail(
            startedAt: Date(), origin: nil, fixes: [],
            label: label, resolvedOriginLabel: nil
        )
        activeTrail = trail
        services.breadcrumbStore.save(trail)
        lastCommittedFix = nil
        startStreaming()
        isEngaged = true
    }

    /// Turn the location manager on for background trail recording. Heading is
    /// optional — simulators and some iPads have no magnetometer. With
    /// While-Using access iOS shows its own indicator while the app uses
    /// location in the background; `showsBackgroundLocationIndicator`
    /// "affects only apps that received Always authorization" (Apple), which
    /// this app never asks for, so it is not set.
    private func startStreaming() {
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        }
    }

    /// Restart recording on the restored trail after the app was killed or
    /// relaunched mid-trail. No-op without a trail, while already engaged, or
    /// without location access. The throttle continues from the last fix.
    func resume() {
        guard let trail = activeTrail, !isEngaged else { return }
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
        lastCommittedFix = trail.fixes.last
        startStreaming()
        isEngaged = true
    }

    /// Stop recording. Battery returns to baseline immediately. A trail still
    /// on disk stays loaded so the user can re-engage or clear it later; one
    /// the store has already archived or removed ("End and save") is dropped
    /// from memory too, so nothing keeps showing or re-saving it.
    func disengage() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        manager.allowsBackgroundLocationUpdates = false
        isEngaged = false
        pendingEngage = (nil, false)
        if !services.breadcrumbStore.hasActiveTrail() {
            activeTrail = nil
            lastCommittedFix = nil
        }
    }

    /// "End and save": file the trail in the archive and stop recording. The
    /// trail held here is handed over too, so fixes a failed save left off
    /// disk are archived rather than dropped with it.
    /// `disengage` runs behind the store's archive write, so it drops the
    /// in-memory trail only once the active file is gone. True when it was
    /// dropped; false when the archive could not be read or written and the
    /// trail is still on disk, where it stays loaded.
    func endAndArchive() -> Bool {
        services.breadcrumbStore.archiveActive(live: activeTrail)
        disengage()
        return activeTrail == nil
    }

    /// Delete All My Data: stop recording and drop the in-memory trail so an
    /// engaged recorder cannot write the erased trail back on its next fix.
    /// The purge removes the files itself.
    func forgetAfterPurge() {
        disengage()
        activeTrail = nil
        lastCommittedFix = nil
        latestLocation = nil
        latestHeading = nil
    }

    /// User-confirmed delete. Stops recording AND clears the trail
    /// from disk. Always-confirm semantics enforced by the caller. True when
    /// the trail is gone; false when its file could not be removed, and the
    /// trail stays loaded, as it is still on disk.
    func clearTrail() -> Bool {
        disengage()
        guard services.breadcrumbStore.clear() else { return false }
        activeTrail = nil
        lastCommittedFix = nil
        return true
    }

    // MARK: - Throttle gate

    private func shouldCommit(_ candidate: CLLocation) -> Bool {
        // Drop garbage fixes outright — a horizontalAccuracy <= 0
        // indicates an invalid CLLocation per Apple docs. Don't pollute
        // the trail with those.
        guard candidate.horizontalAccuracy > 0 else { return false }
        // Cap accepted accuracy at 100 m — anything looser is more
        // likely to lead the user astray than help them. The UI also
        // signals "wait for a better fix" at this threshold.
        guard candidate.horizontalAccuracy <= 100 else { return false }

        guard let last = lastCommittedFix else { return true }
        let elapsed = candidate.timestamp.timeIntervalSince(last.timestamp)
        if elapsed >= Self.timeCommitSeconds { return true }
        let dist = candidate.distance(from: last.asCLLocation)
        if dist >= Self.movementCommitMeters { return true }
        return false
    }

    private func commit(_ loc: CLLocation) {
        let fix = BreadcrumbFix(from: loc)
        guard var trail = activeTrail else { return }
        // First fix becomes the origin.
        if trail.origin == nil { trail.origin = fix }
        trail.fixes.append(fix)
        activeTrail = trail
        lastCommittedFix = fix
        services.breadcrumbStore.save(trail)
    }
}

// MARK: - CLLocationManagerDelegate

extension BreadcrumbRecorder: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.applyAuthorization(status, manager: manager) }
    }

    /// A grant that answers the prompt `engage()` raised finishes that engage.
    /// A grant that arrives while a trail is already engaged starts the
    /// streams that couldn't run before. A refusal drops the pending engage,
    /// and a revocation while engaged stops recording (the trail stays on
    /// disk), so the screen does not show a recording that gets no fixes.
    @MainActor
    private func applyAuthorization(_ status: CLAuthorizationStatus, manager: CLLocationManager) {
        authorizationStatus = status
        guard status != .notDetermined else { return }
        let granted = status == .authorizedWhenInUse || status == .authorizedAlways
        let pending = pendingEngage
        pendingEngage = (nil, false)
        if pending.requested, granted, !isEngaged {
            engage(label: pending.label)
            return
        }
        if isEngaged, !granted {
            disengage()
            return
        }
        guard isEngaged, granted else { return }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.latestLocation = loc
            if self.shouldCommit(loc) {
                self.commit(loc)
            }
            // Forward to the ambient service so the AI's
            // cache fast-path works during a Get-Me-Back session too.
            self.services.ambientLocationService.record(loc)
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        Task { @MainActor in
            self.latestHeading = newHeading
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError _: Error) {
        // Common during a poor-fix interlude; not actionable here.
        // The UI's accuracy ribbon handles user-visible feedback.
    }
}

/// The services the breadcrumb recorder reads, and nothing else. Each
/// accessor resolves on use, as the container's do.
struct BreadcrumbServices: Sendable {
    private let container: AppDependencies

    init(_ container: AppDependencies) { self.container = container }

    var ambientLocationService: AmbientLocationService { container.location.ambientLocationService }
    var breadcrumbStore: BreadcrumbStore { container.location.breadcrumbStore }
}
