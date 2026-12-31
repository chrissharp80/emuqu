import Foundation

/// A Polar SDK callback, reduced to what the app acts on.
///
/// The SDK raises its observer callbacks on its own queue. A separate
/// `Task { @MainActor }` per callback would not be guaranteed to run in order,
/// so a disconnect could be applied after the reconnect that followed it,
/// clearing the new link's readiness. Events are yielded in order into one
/// stream and applied one at a time.
enum StrapEvent: Sendable {
    case connecting(deviceId: String)
    /// `peripheralId` is the strap's CoreBluetooth identifier, which the
    /// standard Heart Rate Service subscription attaches by.
    case connected(deviceId: String, name: String, peripheralId: UUID? = nil)
    case disconnected(deviceId: String, loss: StrapLinkLoss)
    case featureReady(deviceId: String, feature: StrapFeature)
    case readinessSummary(deviceId: String, ready: Set<StrapFeature>, unavailable: Set<StrapFeature>)
    case powerOn
    case powerOff
    case battery(deviceId: String, level: UInt)
    case deviceInformation(deviceId: String, uuid: String, value: String)
    case deviceInformationKey(deviceId: String, key: String, value: String)
}

/// Why a link dropped, and whether anything should try to get it back.
enum StrapLinkLoss: Equatable, Sendable {
    /// Range, radio or power. The SDK reconnects on its own.
    case connectionLost
    /// The pairing is unusable. Only the user can repair it.
    case pairingLost(reason: String)
    /// iOS started pairing and the strap turned the negotiation down. Polar's
    /// SDK does not count this as a lost pairing (`retryPairing`): a new
    /// connection attempt is made.
    case pairingRejected(reason: String)
    /// A device command the app sent (restart, power off) ended the link on purpose.
    case deviceCommand

    var needsUserRepair: Bool {
        if case .pairingLost = self { return true }
        return false
    }
}

/// Ordered delivery of `StrapEvent`s from any thread to the main actor.
final class StrapEventPump: Sendable {
    let events: AsyncStream<StrapEvent>
    private let continuation: AsyncStream<StrapEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream.makeStream(of: StrapEvent.self, bufferingPolicy: .unbounded)
    }

    /// Callable from the SDK's queue. Yield order is delivery order.
    func send(_ event: StrapEvent) { continuation.yield(event) }

    func finish() { continuation.finish() }
}

/// What the link coordinator remembers between events. Owned by
/// `PolarManager`, not observed: none of it is for display.
@MainActor
final class StrapLinkRuntime {
    let pump = StrapEventPump()
    let signal = StrapSignal()

    var deliveryTask: Task<Void, Never>?
    /// The long-lived heart-rate subscription for the current link.
    var feedTask: Task<Void, Never>?
    /// Watches the feed and applies `StrapFeedHealth` decisions.
    var healthTask: Task<Void, Never>?
    /// Settles readiness if the SDK never delivers its summary.
    var settleTask: Task<Void, Never>?
    /// Reads the strap's recording status once its recording feature is usable.
    var statusCheckTask: Task<Void, Never>?
    /// Ends a session's wait for a strap that is not coming back.
    var reconnectDeadlineTask: Task<Void, Never>?
    /// Lets go of the strap once the app has been in the background for the
    /// grace period (`PolarManager.holdStrapForBackground`).
    var backgroundReleaseTask: Task<Void, Never>?
    /// The wall-clock moment that hold ends. Judged by the clock, not by a
    /// timer, which does not run while the app is suspended.
    var backgroundReleaseAt: Date?
    /// The strap was let go in the background and is connected again on the
    /// way back. Kept on disk (`StrapBackgroundRelease`) so a relaunch in
    /// between does not lose it.
    var releasedForBackground: Bool {
        get { StrapBackgroundRelease.isMarked }
        set { StrapBackgroundRelease.isMarked = newValue }
    }

    var linkedAt: Date?
    /// The linked strap's CoreBluetooth identifier, set with each link.
    var linkedPeripheralId: UUID?
    var settledAt: Date?
    var lastSampleAt: Date?
    /// What the latest sample said about skin contact.
    var lastSampleContact: StrapSkinContact = .notReported
    var lastResubscribeAt: Date?
    var lastLinkResetAt: Date?

    /// The user asked to disconnect; the drop that follows is not a loss.
    var userDisconnectRequested = false
    /// The health policy reset the link; reconnect as soon as it drops.
    var linkResetInProgress = false
    /// The strap this app is trying to get back after an unexpected drop.
    var reconnectTargetId: String?
    /// Pairing negotiations the strap has turned down since it last linked.
    var consecutivePairingRejections = 0

    /// Asks for a connect that dropped before the link came up again, after
    /// `StrapLinkConstants.preLinkReconnectDelay`.
    var preLinkRetryTask: Task<Void, Never>?
    /// Such drops since the last link or the user's connect.
    var preLinkDrops = 0
    /// The waits between them; a test shortens them.
    var preLinkReconnectDelays = StrapLinkConstants.preLinkReconnectDelays

    /// When the app last asked the SDK to connect, and whether the app's own
    /// Heart Rate Service connection already held the strap then. A link that
    /// follows within `StrapLinkConstants.sharedLinkMaxSec` of a request the
    /// app's own connection could not have answered was already open.
    var connectRequestedAt: Date?
    var heartRateLinkHeldAtRequest = false
    /// When the app's own last link ended (a drop, the user's disconnect, a
    /// reset). A connect asked for within
    /// `StrapLinkConstants.ownLinkSettleSec` of it is not judged.
    var ownLinkEndedAt: Date?
    /// The current link was already open when the app asked: another app on
    /// the phone holds the strap.
    var linkWasAlreadyOpen = false

    /// Forgets pending re-asks; a link or the user's own connect starts over.
    func resetPreLinkRetries() {
        preLinkRetryTask?.cancel()
        preLinkRetryTask = nil
        preLinkDrops = 0
    }

    /// Nonisolated: it reads only `Sendable` stored properties (the tasks and
    /// the pump). An `isolated deinit` crashes the process ("pointer being
    /// freed was not allocated") when the owner is released on the main
    /// actor under XCTest.
    deinit {
        [deliveryTask, feedTask, healthTask, settleTask, statusCheckTask, reconnectDeadlineTask, backgroundReleaseTask, preLinkRetryTask]
            .forEach { $0?.cancel() }
        pump.finish()
    }

    /// Stop everything that belongs to one link.
    func cancelLinkTasks() {
        [feedTask, healthTask, settleTask, statusCheckTask].forEach { $0?.cancel() }
        feedTask = nil
        healthTask = nil
        settleTask = nil
        statusCheckTask = nil
        linkedAt = nil
        settledAt = nil
        lastSampleAt = nil
        lastSampleContact = .notReported
        lastResubscribeAt = nil
        linkWasAlreadyOpen = false
    }
}

/// The mark that the strap was let go because the app went to the
/// background, so the next open connects it again. On disk, not in memory:
/// iOS ends and relaunches the app in the background between that release
/// and the next open (a Health delivery, an overnight wake), and a mark held
/// in memory did not survive it.
enum StrapBackgroundRelease {
    private static let key = "PolarManager.releasedForBackground"

    static var isMarked: Bool {
        get { SharedUserDefaults.appGroup.bool(forKey: key) }
        set { SharedUserDefaults.appGroup.set(newValue, forKey: key) }
    }
}
