// When the 90-day Trash expiry runs: once a launch, after iCloud can no longer
// hold a restore this device has not read.

import Foundation

/// Runs the 90-day Trash expiry once a launch, and only once iCloud can no
/// longer hold a restore this device has not read: at once when `mayExpire`
/// says so (`CloudKitSyncManager.mayExpireTrash`), otherwise at the first
/// pull of the launch that reads iCloud to its end with no error
/// (`cloudKitPullRead`) from `source`, whichever sync makes it. A launch sync
/// skipped because the last one was recent, or because one was running,
/// leaves the expiry to that pull.
@MainActor
final class TrashExpiryTrigger {
    private let center: NotificationCenter
    /// The sync manager whose pulls count; nil for any poster.
    private let source: AnyObject?
    private let mayExpire: @MainActor () -> Bool
    private let expire: @MainActor () -> Void
    private var observer: NSObjectProtocol?
    private var armed = false
    /// Whether the expiry has been started this launch.
    private(set) var hasRun = false

    init(
        center: NotificationCenter = .default, source: AnyObject? = nil,
        mayExpire: @escaping @MainActor () -> Bool, expire: @escaping @MainActor () -> Void
    ) {
        self.center = center
        self.source = source
        self.mayExpire = mayExpire
        self.expire = expire
    }

    /// Starts the expiry now if it may run, else waits for the pull. Only
    /// the first call does anything.
    func arm() {
        guard !armed else { return }
        armed = true
        guard !mayExpire() else { return fire() }
        observer = center.addObserver(forName: .cloudKitPullRead, object: source, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.pullRead() }
        }
    }

    private func pullRead() {
        guard !hasRun, mayExpire() else { return }
        fire()
    }

    private func fire() {
        hasRun = true
        if let observer { center.removeObserver(observer) }
        observer = nil
        expire()
    }
}
