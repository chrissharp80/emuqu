@testable import Emuqu
import XCTest

/// Heart rate from the moment Connect is tapped.
///
/// ## Why this exists
///
/// Putting a strap on at bedtime and tapping Connect is all a night needs, and
/// the bpm is what tells the user it worked. The SDK's connect waits for an
/// advertisement and then sets every Polar service up, which can take
/// minutes; heart rate needs one service and one subscription. These pin
/// the connect: the standard Heart Rate Service subscription starts with the
/// SDK's connect, not after it; a strap with no saved identifier is found by
/// its advertised name; a silent attempt is ended and tried again; a drop
/// before the link keeps the connect going; the SDK's link, however late,
/// takes over from an attempt in flight; a link from a strap the user moved
/// away from is let go; and a lost pairing says how to repair it.
@MainActor
final class StrapConnectHeartRateTests: XCTestCase {
    private func connecting(_ radio: FakeStrapRadio) -> (PolarManager, StrapDiscoveryCoordinator) {
        let manager = PolarManager(radio: radio)
        manager.discoveryResults.preLinkAttemptSec = 0.1
        let discovery = StrapDiscoveryCoordinator(
            link: manager.link, found: manager.discoveryResults, pairings: manager.pairings,
            stream: manager.stream, prepareRadio: {}
        )
        return (manager, discovery)
    }

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(TestTiming.s(timeout))
        while !condition() {
            guard Date() < deadline else { return false }
            await sleepQuietly(20_000_000, context: "test wait")
        }
        return true
    }

    private func subscriptions(_ radio: FakeStrapRadio) -> Int {
        radio.calls.filter { $0 == .startHrStreaming }.count
    }

    private func connects(_ radio: FakeStrapRadio, _ deviceId: String) -> Int {
        radio.calls.filter { $0 == .connect(deviceId) }.count
    }

    /// The pairings a link writes, put back afterwards.
    private func keepingPairings(_ body: @MainActor () async -> Void) async {
        let defaults = SharedUserDefaults.appGroup
        let devices = defaults.object(forKey: UserDefaultsKeys.knownDevices)
        let connectedTime = defaults.object(forKey: UserDefaultsKeys.lastConnectedTime)
        await body()
        defaults.set(devices, forKey: UserDefaultsKeys.knownDevices)
        defaults.set(connectedTime, forKey: UserDefaultsKeys.lastConnectedTime)
    }

    // MARK: - Connect

    /// The SDK's connect is not held back for heart rate, and heart rate is
    /// not held back for the SDK.
    func testConnectStartsTheSDKAndHeartRateTogether() async {
        let deviceId = "CONNECT1"
        let saved = UUID()
        StrapPairingStore.savePeripheralId(saved, for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)

        discovery.connect(deviceId: deviceId)

        XCTAssertEqual(radio.calls.first, .connect(deviceId), "the SDK's connect waited for heart rate")
        let subscribed = await waitUntil { radio.hrPeripheralIds.contains(saved) }
        XCTAssertTrue(subscribed, "heart rate did not start with the connect")
        XCTAssertEqual(manager.connectionState, .connecting)
        discovery.cancelConnection()
    }

    /// A beat that arrives before the SDK's link is the bpm the badge shows.
    func testABeatBeforeTheLinkIsShown() async {
        let deviceId = "CONNECT2"
        StrapPairingStore.savePeripheralId(UUID(), for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        radio.queueHeartRate(bpm: 63, rrsMs: [952])
        let (manager, discovery) = connecting(radio)

        discovery.connect(deviceId: deviceId)

        let shown = await waitUntil { manager.freshHeartRate == 63 }
        XCTAssertTrue(shown)
        let badge = ConnectionStatusBadge.content(
            state: manager.connectionState, feed: manager.feedStatus, heartRate: manager.freshHeartRate
        )
        XCTAssertEqual(badge.text, String(localized: "\(63) bpm", bundle: LanguageManager.appBundle))
        discovery.cancelConnection()
    }

    /// A first pairing or a reinstall has no saved identifier: the strap is
    /// found by its advertised name, and the identifier is kept.
    func testAStrapWithNoSavedIdentifierIsFoundByName() async {
        let deviceId = "CONNECT3"
        let named = UUID()
        StrapPairingStore.removePeripheralId(for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        radio.advertise(peripheralId: named)
        let (_, discovery) = connecting(radio)

        discovery.connect(deviceId: deviceId)

        let subscribed = await waitUntil { radio.hrPeripheralIds.contains(named) }
        XCTAssertTrue(subscribed, "no heart rate without a saved identifier")
        XCTAssertEqual(StrapPairingStore.peripheralId(for: deviceId), named)
        discovery.cancelConnection()
    }

    /// iOS can know a strap paired again by a new identifier; a saved one
    /// that stays silent is replaced by the one found by name.
    func testASilentSavedIdentifierIsLookedUpAgainByName() async {
        let deviceId = "CONNECT4"
        let named = UUID()
        StrapPairingStore.savePeripheralId(UUID(), for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        radio.advertise(peripheralId: named)
        let (_, discovery) = connecting(radio)

        discovery.connect(deviceId: deviceId)

        let found = await waitUntil(8) { radio.hrPeripheralIds.contains(named) }
        XCTAssertTrue(found, "a stale saved identifier was retried for ever")
        discovery.cancelConnection()
    }

    /// An attempt with no beat is ended and another opened, which connects the
    /// Heart Rate Service again.
    func testASilentAttemptIsEndedAndTriedAgain() async {
        let deviceId = "CONNECT5"
        StrapPairingStore.savePeripheralId(UUID(), for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        let (_, discovery) = connecting(radio)

        discovery.connect(deviceId: deviceId)

        let retried = await waitUntil { self.subscriptions(radio) >= 2 }
        XCTAssertTrue(retried, "a silent heart-rate attempt was never retried")
        discovery.cancelConnection()
    }

    /// A connect to another strap replaces the pending one in the SDK too.
    func testConnectingToAnotherStrapAbandonsThePendingOne() {
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)

        discovery.connect(deviceId: "CONNECT6A")
        XCTAssertEqual(radio.heartRateReleases, 0)
        discovery.connect(deviceId: "CONNECT6B")

        XCTAssertTrue(radio.calls.contains(.disconnect("CONNECT6A")), "the SDK could still link the strap the user left")
        XCTAssertEqual(radio.heartRateReleases, 1, "the app's own connection kept the strap the user left")
        XCTAssertEqual(manager.pendingDeviceId, "CONNECT6B")
        discovery.cancelConnection()
    }

    // MARK: - A drop before the link

    /// Out of range or still waking: the connect stays a connect, asked for
    /// again after its wait, and heart rate keeps being tried.
    func testADropBeforeTheLinkKeepsTheConnectGoing() async {
        let deviceId = "CONNECT7"
        StrapPairingStore.savePeripheralId(UUID(), for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        manager.linkRuntime.preLinkReconnectDelays = [0.2]
        discovery.connect(deviceId: deviceId)

        manager.linkEvents.apply(.disconnected(deviceId: deviceId, loss: .connectionLost))

        XCTAssertEqual(manager.connectionState, .connecting)
        XCTAssertEqual(manager.pendingDeviceId, deviceId)
        XCTAssertEqual(connects(radio, deviceId), 1, "the connect was asked for again before its wait")
        let reasked = await waitUntil { self.connects(radio, deviceId) == 2 }
        XCTAssertTrue(reasked, "the connect was not asked for again")
        let retried = await waitUntil { self.subscriptions(radio) >= 2 }
        XCTAssertTrue(retried, "heart rate was abandoned with the drop")
        discovery.cancelConnection()
    }

    /// Drops that come faster than the wait never pile up connects: each one
    /// replaces the wait with a longer one. Asked for at once, the SDK's
    /// few-second cutoff of each connect made a new connect every three
    /// seconds all night.
    func testDropsBeforeTheLinkDoNotPileUpConnects() async {
        let deviceId = "CONNECT7B"
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        manager.linkRuntime.preLinkReconnectDelays = [1, 1.5]
        discovery.connect(deviceId: deviceId)

        for _ in 0 ..< 3 {
            manager.linkEvents.apply(.disconnected(deviceId: deviceId, loss: .connectionLost))
        }
        await sleepQuietly(300_000_000, context: "test: inside the wait")
        XCTAssertEqual(connects(radio, deviceId), 1, "a drop asked for the connect again before its wait")
        let reasked = await waitUntil { self.connects(radio, deviceId) == 2 }
        XCTAssertTrue(reasked, "the connect was not asked for again after the wait")
        await sleepQuietly(1_000_000_000, context: "test: no further drop")
        XCTAssertEqual(connects(radio, deviceId), 2, "three drops asked for more than one connect")
        discovery.cancelConnection()
    }

    func testTheWaitBeforeAskingAgainGrowsAndThenHolds() {
        let delays: [TimeInterval] = [2, 5, 10]
        XCTAssertEqual(StrapLinkConstants.preLinkReconnectDelay(afterDrops: 0, delays: delays), 2)
        XCTAssertEqual(StrapLinkConstants.preLinkReconnectDelay(afterDrops: 2, delays: delays), 10)
        XCTAssertEqual(StrapLinkConstants.preLinkReconnectDelay(afterDrops: 7, delays: delays), 10)
    }

    // MARK: - Another app holding the strap

    /// A link that comes up the moment the app asks was already open in
    /// another app. With no beat and no ready feature ten seconds in, the
    /// user is told; the first beat takes it back.
    func testALinkAlreadyOpenInAnotherAppIsCalledOutWhenSetupShowsNothing() async throws {
        let deviceId = "CONNECT20"
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        discovery.connect(deviceId: deviceId)
        XCTAssertNotNil(manager.linkRuntime.connectRequestedAt, "the user's connect was not recorded")
        manager.linkRuntime.connectRequestedAt = Date()
        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 \(deviceId)"))
        }
        let linkedAt = try XCTUnwrap(manager.linkRuntime.linkedAt)

        manager.linkEvents.evaluateFeedHealth(now: linkedAt.addingTimeInterval(5))
        XCTAssertFalse(manager.setupSlowedByAnotherApp, "called out before the setup had its ten seconds")
        manager.linkEvents.evaluateFeedHealth(now: linkedAt.addingTimeInterval(11))
        XCTAssertTrue(manager.setupSlowedByAnotherApp, "a shared link showing nothing was not called out")
        manager.link.noteSample(at: Date(), skinContact: .notReported)
        XCTAssertFalse(manager.setupSlowedByAnotherApp, "a beat did not take the notice back")
        manager.linkRuntime.cancelLinkTasks()
        discovery.cancelConnection()
    }

    /// A link that comes up at once because the app's own Heart Rate Service
    /// connection already held the strap is the app's, not another app's.
    func testALinkTheAppsHeartRateConnectionHeldIsNotBlamedOnAnotherApp() async throws {
        let deviceId = "CONNECT23"
        let radio = FakeStrapRadio()
        radio.holdHeartRateLink(true)
        let (manager, discovery) = connecting(radio)
        discovery.connect(deviceId: deviceId)
        XCTAssertNotNil(manager.linkRuntime.connectRequestedAt, "the user's connect was not recorded")
        XCTAssertTrue(manager.linkRuntime.heartRateLinkHeldAtRequest, "the app's own connection was not asked")
        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 \(deviceId)"))
        }
        let linkedAt = try XCTUnwrap(manager.linkRuntime.linkedAt)

        manager.linkEvents.evaluateFeedHealth(now: linkedAt.addingTimeInterval(30))
        XCTAssertFalse(manager.setupSlowedByAnotherApp)
        manager.linkRuntime.cancelLinkTasks()
        discovery.cancelConnection()
    }

    /// A connect right after the app's own link ended may land on that link
    /// before iOS takes it down; it is not blamed on another app.
    func testAReconnectRightAfterTheAppsOwnLinkIsNotJudged() async throws {
        let deviceId = "CONNECT22"
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        manager.linkRuntime.ownLinkEndedAt = Date()
        discovery.connect(deviceId: deviceId)
        XCTAssertNil(manager.linkRuntime.connectRequestedAt, "a connect on the heels of the app's own link was judged")
        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 \(deviceId)"))
        }
        let linkedAt = try XCTUnwrap(manager.linkRuntime.linkedAt)
        manager.linkEvents.evaluateFeedHealth(now: linkedAt.addingTimeInterval(30))
        XCTAssertFalse(manager.setupSlowedByAnotherApp)
        manager.linkRuntime.cancelLinkTasks()
        discovery.cancelConnection()
    }

    /// A link the app had to wait for is its own, however slow its setup.
    func testALinkTheAppMadeIsNotBlamedOnAnotherApp() async throws {
        let deviceId = "CONNECT21"
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        discovery.connect(deviceId: deviceId)
        manager.linkRuntime.connectRequestedAt = Date().addingTimeInterval(-2)
        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 \(deviceId)"))
        }
        let linkedAt = try XCTUnwrap(manager.linkRuntime.linkedAt)

        manager.linkEvents.evaluateFeedHealth(now: linkedAt.addingTimeInterval(30))
        XCTAssertFalse(manager.setupSlowedByAnotherApp)
        manager.linkRuntime.cancelLinkTasks()
        discovery.cancelConnection()
    }

    /// The SDK's link, however late, is the one the UI was waiting for. An
    /// attempt still looking the strap up when the link comes up yields to
    /// the feed: the feed's is the only subscription.
    func testALateLinkTakesOverFromAnAttemptInFlight() async {
        let deviceId = "CONNECT8"
        let named = UUID()
        StrapPairingStore.removePeripheralId(for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let radio = FakeStrapRadio()
        radio.advertise(peripheralId: named, after: 0.5)
        let (manager, discovery) = connecting(radio)
        discovery.connect(deviceId: deviceId)
        let looking = await waitUntil { radio.peripheralLookups == 1 }
        XCTAssertTrue(looking, "no attempt was in flight")
        manager.linkEvents.apply(.disconnected(deviceId: deviceId, loss: .connectionLost))

        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 \(deviceId)", peripheralId: named))
            XCTAssertEqual(manager.connectionState, .connected)
            XCTAssertNil(manager.pendingDeviceId)
            await sleepQuietly(1_200_000_000, context: "test: the lookup answers after the link")
            XCTAssertEqual(radio.peripheralLookups, 1)
            XCTAssertEqual(radio.hrPeripheralIds, [named], "the attempt subscribed after the link and took the feed's subscription")
        }
        manager.linkRuntime.cancelLinkTasks()
    }

    /// A link from the strap the user moved away from, already on its way
    /// when they tapped another, is let go rather than adopted.
    func testALinkFromAnotherStrapWhileConnectingIsLetGo() async {
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        discovery.connect(deviceId: "CONNECT12B")

        manager.linkEvents.apply(.connected(deviceId: "CONNECT12A", name: "Polar H10 CONNECT12A"))

        XCTAssertEqual(manager.connectionState, .connecting)
        XCTAssertEqual(manager.pendingDeviceId, "CONNECT12B")
        XCTAssertNil(manager.connectedDeviceId)
        XCTAssertTrue(radio.calls.contains(.disconnect("CONNECT12A")), "the other strap was kept")

        manager.linkEvents.apply(.disconnected(deviceId: "CONNECT12A", loss: .connectionLost))
        XCTAssertEqual(manager.pendingDeviceId, "CONNECT12B", "the other strap's drop ended this connect")

        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: "CONNECT12B", name: "Polar H10 CONNECT12B"))
        }
        XCTAssertEqual(manager.connectedDeviceId, "CONNECT12B")
        manager.linkRuntime.cancelLinkTasks()
        discovery.cancelConnection()
    }

    /// A strap a session kept the identity of drops while the user's connect
    /// to another is pending: that drop is not this connect's.
    func testADropOfAnotherStrapDoesNotEndThePendingConnect() {
        let radio = FakeStrapRadio()
        let (manager, discovery) = connecting(radio)
        discovery.connect(deviceId: "CONNECT13B")
        manager.linkState.connectedDeviceId = "CONNECT13A"

        manager.linkEvents.apply(.disconnected(deviceId: "CONNECT13A", loss: .connectionLost))

        XCTAssertEqual(manager.connectionState, .connecting)
        XCTAssertEqual(manager.pendingDeviceId, "CONNECT13B", "the other strap's drop ended this connect")
        discovery.cancelConnection()
    }

    // MARK: - Finding the strap

    func testAStrapIsRecognisedByTheIdAtTheEndOfItsName() {
        XCTAssertTrue(StandardHeartRateLink.advertisedName("Polar H10 A1B2C3D4", isStrap: "A1B2C3D4"))
        XCTAssertTrue(StandardHeartRateLink.advertisedName("Polar Sense b5a2d12f", isStrap: "B5A2D12F"))
        XCTAssertFalse(StandardHeartRateLink.advertisedName("Polar H10 A1B2C3D4", isStrap: "B5A2D12F"))
        XCTAssertFalse(StandardHeartRateLink.advertisedName(nil, isStrap: "A1B2C3D4"))
    }

    /// A subscription on a strap whose connect has not completed connects
    /// again rather than waiting on it.
    func testAConnectThatHasNotCompletedIsIssuedAgain() {
        let strap = UUID()
        XCTAssertEqual(StandardHeartRateLink.attachStep(heldId: strap, heldState: .connected, for: strap), .subscribe)
        XCTAssertEqual(StandardHeartRateLink.attachStep(heldId: strap, heldState: .connecting, for: strap), .connect)
        XCTAssertEqual(StandardHeartRateLink.attachStep(heldId: UUID(), heldState: .connected, for: strap), .connect)
        XCTAssertEqual(StandardHeartRateLink.attachStep(heldId: nil, heldState: nil, for: strap), .connect)
    }

    // MARK: - A lost pairing

    func testALostPairingForgetsTheSavedIdentifierAndAsksForARepair() {
        let deviceId = "CONNECT9"
        StrapPairingStore.savePeripheralId(UUID(), for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let manager = PolarManager(radio: FakeStrapRadio())
        manager.connectForTest(id: deviceId, type: .h10)
        manager.linkState.readiness.linkEstablished()
        manager.pairings.knownDevices = [PolarManager.KnownDevice(id: deviceId, name: "Polar H10 \(deviceId)", deviceType: .h10)]

        manager.linkEvents.apply(.disconnected(deviceId: deviceId, loss: .pairingLost(reason: "test")))

        XCTAssertNil(StrapPairingStore.peripheralId(for: deviceId), "a stale identifier outlived the pairing")
        XCTAssertTrue(manager.strapNeedsRepair)
    }

    func testANewLinkEndsTheRepairNotice() async {
        let deviceId = "CONNECT10"
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }
        let manager = PolarManager(radio: FakeStrapRadio())
        manager.linkState.pairingLostDeviceId = deviceId
        manager.pairings.knownDevices = [PolarManager.KnownDevice(id: deviceId, name: "Polar H10 \(deviceId)", deviceType: .h10)]
        XCTAssertTrue(manager.strapNeedsRepair)

        await keepingPairings {
            manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 \(deviceId)"))
        }

        XCTAssertFalse(manager.strapNeedsRepair)
        manager.linkRuntime.cancelLinkTasks()
    }

    /// The app's own Forget clears the identifier as well as the pairing.
    func testForgettingAStrapForgetsItsSavedIdentifier() async {
        let deviceId = "CONNECT11"
        StrapPairingStore.savePeripheralId(UUID(), for: deviceId)
        defer { StrapPairingStore.removePeripheralId(for: deviceId) }

        await keepingPairings {
            StrapPairings().removeKnownDevice(id: deviceId)
        }

        XCTAssertNil(StrapPairingStore.peripheralId(for: deviceId))
    }
}
