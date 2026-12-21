import Foundation
import Network
import os
import StoreKit

/// What one AppTransaction lookup answered (`StoreKitManager.verifyAppTransaction`).
enum AppTransactionLookup: Equatable {
    case verified
    case unverified
    /// `StoreKitError.networkError`: the App Store could not be reached.
    case offline
    /// Any other error. Nothing in this process would answer it differently,
    /// so it is not tried again until the next launch.
    case otherError

    /// A lookup that threw: `StoreKitError.networkError` is the one failure a
    /// later lookup in this process can answer differently.
    init(failure error: Error) {
        if case .some(.networkError) = error as? StoreKitError {
            self = .offline
        } else {
            self = .otherError
        }
    }
}

/// Looks the install up once, and again only after an offline answer, when a
/// system event says the App Store may be reachable now: the network path
/// going from unsatisfied to satisfied, or the app's scene becoming active,
/// whichever comes first. No timer: an offline lookup waits for one of those.
/// Each retry is a fresh lookup, so an offline answer to it waits again.
@MainActor
final class AppTransactionRetry {
    private let lookup: @MainActor () async -> AppTransactionLookup
    private let onVerified: @MainActor () async -> Void
    private let networkReturn: any NetworkReturnEvents
    private(set) var isWaitingForNetwork = false

    init(
        lookup: @escaping @MainActor () async -> AppTransactionLookup,
        onVerified: @escaping @MainActor () async -> Void,
        networkReturn: any NetworkReturnEvents
    ) {
        self.lookup = lookup
        self.onVerified = onVerified
        self.networkReturn = networkReturn
    }

    func start() async {
        await attempt()
    }

    /// The network path came back after an offline answer.
    func retryAfterNetworkReturn() async {
        await retryIfWaiting(trigger: "network returned")
    }

    /// The app's scene became active after an offline answer.
    func retryAfterSceneActive() async {
        await retryIfWaiting(trigger: "scene active")
    }

    private func attempt() async {
        switch await lookup() {
        case .verified: await onVerified()
        case .unverified, .otherError: return
        case .offline: waitForNetwork()
        }
    }

    private func waitForNetwork() {
        guard !isWaitingForNetwork else { return }
        isWaitingForNetwork = true
        debugLog("[StoreKit] AppTransaction offline — waiting for the network or the next foreground", level: .info)
        networkReturn.start { [weak self] in
            Task { @MainActor in await self?.retryAfterNetworkReturn() }
        }
    }

    private func retryIfWaiting(trigger: String) async {
        guard isWaitingForNetwork else { return }
        isWaitingForNetwork = false
        networkReturn.cancel()
        debugLog("[StoreKit] AppTransaction retry — \(trigger)", level: .info)
        await attempt()
    }
}

/// Whether the network path has come back. NWPathMonitor calls its handler
/// "with the current path when start is called" (path_monitor.h), so the
/// first status is a state, not a change: it is recorded and never fires.
/// After it, a move from any unsatisfied status (`.unsatisfied` or
/// `.requiresConnection`) to `.satisfied` fires.
struct NetworkReturnTrigger: Sendable, Equatable {
    private var lastStatus: NWPath.Status?

    mutating func noteStatus(_ status: NWPath.Status) -> Bool {
        defer { lastStatus = status }
        guard let lastStatus else { return false }
        return lastStatus != .satisfied && status == .satisfied
    }
}

/// A source of "the network path came back" events (`NetworkReturnTrigger`).
@MainActor
protocol NetworkReturnEvents: AnyObject {
    func start(onReturn: @escaping @Sendable () -> Void)
    func cancel()
}

/// `NetworkReturnEvents` over `NWPathMonitor`. A monitor cannot be started
/// again once cancelled, so each `start` makes a new one.
@MainActor
final class SystemNetworkReturnEvents: NetworkReturnEvents {
    private var monitor: NWPathMonitor?

    func start(onReturn: @escaping @Sendable () -> Void) {
        cancel()
        let monitor = NWPathMonitor()
        let trigger = OSAllocatedUnfairLock(initialState: NetworkReturnTrigger())
        monitor.pathUpdateHandler = { path in
            let status = path.status
            if trigger.withLock({ $0.noteStatus(status) }) { onReturn() }
        }
        monitor.start(queue: DispatchQueue(label: "com.chrissharp.flowrecovery.appTransactionPath", qos: .utility))
        self.monitor = monitor
    }

    func cancel() {
        monitor?.cancel()
        monitor = nil
    }
}
