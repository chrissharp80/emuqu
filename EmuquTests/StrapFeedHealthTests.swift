@testable import Emuqu
import XCTest

/// Tests for when a silent strap feed is acted on, and how hard.
///
/// Every reconnect makes an H10 enumerate its services again, which on a
/// loaded phone has taken tens of seconds — so a policy that resets the link
/// too eagerly keeps the strap permanently setting up and never delivering.
/// These pin the escalation: describe, re-subscribe over the same link, and
/// only for a recording session, only after that has had its chance, and
/// never twice in quick succession, reset the link. Outside a session the
/// re-subscribe repeats instead.
final class StrapFeedHealthTests: XCTestCase {
    private typealias Health = StrapFeedHealth

    private let linkedAt = Date(timeIntervalSince1970: 1_788_000_000)

    private func at(_ seconds: TimeInterval) -> Date { linkedAt.addingTimeInterval(seconds) }

    private func inputs(
        now: TimeInterval,
        isLinked: Bool = true,
        settledAt: TimeInterval? = nil,
        lastSampleAt: TimeInterval? = nil,
        lastResubscribeAt: TimeInterval? = nil,
        lastLinkResetAt: TimeInterval? = nil,
        sessionActive: Bool = true,
        lastSampleContact: StrapSkinContact = .notReported
    ) -> Health.Inputs {
        Health.Inputs(
            now: at(now),
            isLinked: isLinked,
            linkedAt: isLinked ? linkedAt : nil,
            settledAt: settledAt.map(at),
            lastSampleAt: lastSampleAt.map(at),
            lastSampleContact: lastSampleContact,
            lastResubscribeAt: lastResubscribeAt.map(at),
            lastLinkResetAt: lastLinkResetAt.map(at),
            sessionActive: sessionActive
        )
    }

    private func decide(_ inputs: Health.Inputs) -> Health.Decision { Health.decide(inputs) }

    // MARK: - Contract

    func testThresholdsMatchTheFieldEvidence() {
        XCTAssertEqual(Health.liveSilenceSec, 15)
        XCTAssertEqual(Health.setupGraceAfterSettleSec, 45)
        XCTAssertEqual(Health.setupGraceUnsettledSec, 90)
        XCTAssertEqual(Health.resubscribeGraceSec, 30)
        XCTAssertEqual(Health.linkResetCooldownSec, 180)
    }

    // MARK: - Status

    func testNoLinkIsWaitingAndDoesNothing() {
        XCTAssertEqual(
            decide(inputs(now: 500, isLinked: false, lastSampleAt: 0)),
            Health.Decision(status: .waitingForStrap, action: .none)
        )
    }

    func testRecentBeatsAreLive() {
        XCTAssertEqual(decide(inputs(now: 100, lastSampleAt: 90)), Health.Decision(status: .live, action: .none))
        XCTAssertEqual(decide(inputs(now: 115, lastSampleAt: 100)), Health.Decision(status: .live, action: .none))
    }

    /// Discovery has been observed at 43 s on a loaded phone: no summary yet
    /// means the strap is still setting up, not stalled.
    func testANewLinkWithoutASummaryIsSettingUpForTheFullAllowance() {
        XCTAssertEqual(decide(inputs(now: 60)), Health.Decision(status: .settingUp, action: .none))
        XCTAssertEqual(decide(inputs(now: 89)), Health.Decision(status: .settingUp, action: .none))
        XCTAssertEqual(decide(inputs(now: 90)).status, .stalled)
    }

    /// After the summary, HR notifications have been seen 17 s later.
    func testAfterTheSummaryTheAllowanceRunsFromTheSummary() {
        XCTAssertEqual(decide(inputs(now: 50, settledAt: 20)).status, .settingUp)
        XCTAssertEqual(decide(inputs(now: 65, settledAt: 20)).status, .stalled)
    }

    func testAFeedThatWentQuietIsStalledAfterTheSilenceAllowance() {
        XCTAssertEqual(decide(inputs(now: 116, lastSampleAt: 100)).status, .stalled)
    }

    // MARK: - Escalation

    /// Re-subscribing costs nothing: the SDK checks locally before the radio.
    func testTheFirstResponseToAStallIsAResubscribe() {
        XCTAssertEqual(decide(inputs(now: 120, lastSampleAt: 100)).action, .resubscribe)
    }

    /// One re-subscribe per stall episode — not one every health check.
    func testTheResubscribeIsNotRepeatedWithinTheSameStall() {
        XCTAssertEqual(
            decide(inputs(now: 125, lastSampleAt: 100, lastResubscribeAt: 120, sessionActive: false)),
            Health.Decision(status: .stalled, action: .none)
        )
    }

    /// A re-subscribe from an earlier episode does not count for this one.
    func testAResubscribeFromAnEarlierStallDoesNotCount() {
        XCTAssertEqual(decide(inputs(now: 320, lastSampleAt: 300, lastResubscribeAt: 120)).action, .resubscribe)
    }

    func testASessionResetsTheLinkOnlyAfterTheResubscribeHadItsChance() {
        XCTAssertEqual(decide(inputs(now: 149, lastSampleAt: 100, lastResubscribeAt: 120)).action, .none)
        XCTAssertEqual(decide(inputs(now: 150, lastSampleAt: 100, lastResubscribeAt: 120)).action, .resetLink)
    }

    /// Outside a session nothing is being lost, so the link is never reset.
    /// The stall is re-subscribed again each time the last re-subscribe has
    /// had its chance, which connects the Heart Rate Service afresh when its
    /// connect never completed.
    func testWithoutASessionTheLinkIsNeverResetAndTheResubscribeRepeats() {
        XCTAssertEqual(
            decide(inputs(now: 149, lastSampleAt: 100, lastResubscribeAt: 120, sessionActive: false)).action,
            .none
        )
        XCTAssertEqual(
            decide(inputs(now: 150, lastSampleAt: 100, lastResubscribeAt: 120, sessionActive: false)).action,
            .resubscribe
        )
        XCTAssertEqual(
            decide(inputs(now: 1_000, lastSampleAt: 100, lastResubscribeAt: 120, sessionActive: false)).action,
            .resubscribe
        )
    }

    /// Resets in quick succession keep the strap permanently enumerating.
    func testLinkResetsRespectTheCooldown() {
        XCTAssertEqual(
            decide(inputs(now: 150, lastSampleAt: 100, lastResubscribeAt: 120, lastLinkResetAt: -29)).action,
            .none
        )
        XCTAssertEqual(
            decide(inputs(now: 150, lastSampleAt: 100, lastResubscribeAt: 120, lastLinkResetAt: -30)).action,
            .resetLink
        )
    }

    // MARK: - Re-subscribe cadence

    func testTheResubscribeCadenceIsShortAndBounded() {
        XCTAssertEqual(Health.resubscribeDelay(afterFailures: -1), 1)
        XCTAssertEqual(Health.resubscribeDelay(afterFailures: 0), 1)
        XCTAssertEqual(Health.resubscribeDelay(afterFailures: 1), 2)
        XCTAssertEqual(Health.resubscribeDelay(afterFailures: 2), 3)
        XCTAssertEqual(Health.resubscribeDelay(afterFailures: 3), 5)
        XCTAssertEqual(Health.resubscribeDelay(afterFailures: 1_000), 5)
    }

    // MARK: - Skin contact

    /// Samples arriving with the sensor off the skin: shown, never acted on.
    func testSamplesWithoutSkinContactShowNoContactAndDoNothing() {
        XCTAssertEqual(
            decide(inputs(now: 105, lastSampleAt: 100, lastSampleContact: .notTouching)),
            Health.Decision(status: .noContact, action: .none)
        )
    }

    /// Silence after a no-contact sample escalates exactly as any silence.
    func testSilenceAfterANoContactSampleStillEscalates() {
        let quiet = decide(inputs(now: 200, lastSampleAt: 100, lastSampleContact: .notTouching))
        let plain = decide(inputs(now: 200, lastSampleAt: 100))
        XCTAssertEqual(quiet, plain)
        XCTAssertEqual(quiet.status, .stalled)
    }
}

/// Outside a session the app lets go of the strap once it has been in the
/// background for a short grace, so another app can have it; a session or
/// work on the strap keeps it, and coming back inside the grace needs no
/// reconnect.
@MainActor
final class StrapBackgroundReleaseTests: XCTestCase {
    private let deviceId = "H10-BACKGROUND"

    private func connectedManager(_ radio: FakeStrapRadio) -> PolarManager {
        let manager = PolarManager(radio: radio)
        manager.connectForTest(id: deviceId, type: .h10)
        manager.linkState.readiness.linkEstablished()
        return manager
    }

    override func setUp() {
        super.setUp()
        StrapBackgroundRelease.isMarked = false
    }

    override func tearDown() {
        StrapBackgroundRelease.isMarked = false
        StrapPairings().removeKnownDevice(id: deviceId)
        super.tearDown()
    }

    /// iOS may end the app in the background and relaunch it before the next
    /// open. The new process still connects the strap the old one let go.
    func testAStrapLetGoIsConnectedAgainOnTheFirstOpenAfterARelaunch() {
        let before = connectedManager(FakeStrapRadio())
        before.linkState.feedStatus = .settingUp
        before.holdStrapForBackground(grace: 60)
        XCTAssertTrue(before.linkRuntime.releasedForBackground)

        let radio = FakeStrapRadio()
        let relaunched = PolarManager(radio: radio)
        relaunched.pairings.knownDevices = [PolarManager.KnownDevice(id: deviceId, name: "Polar H10 \(deviceId)", deviceType: .h10)]
        relaunched.strapReturnedToForeground()

        XCTAssertTrue(radio.calls.contains(.connect(deviceId)), "the strap let go before the relaunch was not connected again")
        XCTAssertFalse(relaunched.linkRuntime.releasedForBackground)
    }

    /// A strap the user disconnected is not connected again by the next open.
    func testAStrapTheUserDisconnectedStaysDisconnectedOnTheNextOpen() {
        let radio = FakeStrapRadio()
        let manager = connectedManager(radio)
        manager.pairings.knownDevices = [PolarManager.KnownDevice(id: deviceId, name: "Polar H10 \(deviceId)", deviceType: .h10)]
        manager.linkRuntime.releasedForBackground = true

        manager.sensorActions.dropLink()
        manager.strapReturnedToForeground()

        XCTAssertFalse(radio.calls.contains(.connect(deviceId)), "a strap the user let go was connected again")
    }

    func testIdleStrapIsLetGoInTheBackground() {
        let radio = FakeStrapRadio()
        let manager = connectedManager(radio)
        XCTAssertTrue(manager.releaseStrapForBackground())
        XCTAssertTrue(radio.calls.contains(.disconnect(deviceId)))
        XCTAssertEqual(manager.connectionState, .disconnected)
    }

    func testStrapIsKeptDuringASession() {
        let radio = FakeStrapRadio()
        let manager = connectedManager(radio)
        manager.stream.beginForTest()
        XCTAssertFalse(manager.releaseStrapForBackground())
        XCTAssertFalse(radio.calls.contains(.disconnect(deviceId)))
    }

    func testStrapIsKeptWhileARecordingIsStopping() {
        let radio = FakeStrapRadio()
        let manager = connectedManager(radio)
        manager.deviceRecording.recordingState = .stopping
        XCTAssertFalse(manager.releaseStrapForBackground())
        XCTAssertFalse(radio.calls.contains(.disconnect(deviceId)))
    }

    /// A download holds the strap from its first question to its last,
    /// between its bounded phases too, when no phase is running.
    func testStrapIsKeptBetweenTheDownloadsPhases() {
        let radio = FakeStrapRadio()
        let manager = connectedManager(radio)
        manager.deviceRecording.transfersInFlight = 1
        XCTAssertNil(manager.deviceRecording.activeTransfer, "the fixture expects no phase running")
        XCTAssertFalse(manager.releaseStrapForBackground())
        XCTAssertFalse(radio.calls.contains(.disconnect(deviceId)))
        manager.deviceRecording.transfersInFlight = 0
    }

    func testDisconnectedStrapHasNothingToLetGo() {
        let manager = PolarManager(radio: FakeStrapRadio())
        XCTAssertFalse(manager.releaseStrapForBackground())
    }

    // MARK: - The grace

    private func liveManager(_ radio: FakeStrapRadio) -> PolarManager {
        let manager = connectedManager(radio)
        manager.linkState.feedStatus = .live
        manager.pairings.knownDevices = []
        return manager
    }

    private func waitForRelease(_ radio: FakeStrapRadio, within seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !radio.calls.contains(.disconnect(deviceId)), Date() < deadline {
            await sleepQuietly(20_000_000, context: "test wait")
        }
        return radio.calls.contains(.disconnect(deviceId))
    }

    /// A trip to Settings and back keeps a strap that is delivering, with
    /// nothing to reconnect.
    func testComingBackInsideTheGraceKeepsTheStrap() {
        let radio = FakeStrapRadio()
        let manager = liveManager(radio)

        manager.holdStrapForBackground(grace: 60)
        XCTAssertFalse(radio.calls.contains(.disconnect(deviceId)), "the strap was let go at once")
        manager.strapReturnedToForeground()

        XCTAssertNil(manager.linkRuntime.backgroundReleaseTask)
        XCTAssertFalse(radio.calls.contains(.disconnect(deviceId)))
        XCTAssertFalse(radio.calls.contains(.connect(deviceId)), "a strap still held was connected again")
        XCTAssertEqual(manager.connectionState, .connected)
    }

    /// No beats, nothing wakes the suspended app: the strap goes at once.
    func testAStrapWithNoBeatsIsLetGoAtOnce() {
        let radio = FakeStrapRadio()
        let manager = connectedManager(radio)
        manager.linkState.feedStatus = .settingUp

        manager.holdStrapForBackground(grace: 60)

        XCTAssertTrue(radio.calls.contains(.disconnect(deviceId)), "a silent strap was held in the background")
        XCTAssertTrue(manager.linkRuntime.releasedForBackground)
    }

    /// A connect still pending is cancelled at once, not left open for hours.
    func testAConnectStillPendingIsCancelledAtOnce() {
        let radio = FakeStrapRadio()
        let manager = PolarManager(radio: radio)
        manager.linkState.connectionState = .connecting
        manager.linkState.pendingDeviceId = deviceId

        manager.holdStrapForBackground(grace: 60)

        XCTAssertTrue(radio.calls.contains(.disconnect(deviceId)))
        XCTAssertEqual(manager.connectionState, .disconnected)
    }

    /// The hold is judged by the wall clock: a beat past its end lets the
    /// strap go, however long the app's timers were frozen.
    func testABeatPastTheWallClockEndLetsTheStrapGo() async {
        let radio = FakeStrapRadio()
        let manager = liveManager(radio)
        manager.holdStrapForBackground(grace: 60)
        await sleepQuietly(50_000_000, context: "test: the hold starts waiting")

        manager.linkRuntime.backgroundReleaseAt = Date().addingTimeInterval(-1)
        manager.stream.ingestHeartRate([StrapHRSample(hr: 58, rrsMs: [1_034], rrAvailable: true)])

        let released = await waitForRelease(radio, within: 1)
        XCTAssertTrue(released, "a beat past the end of the hold did not end it")
        XCTAssertNil(manager.linkRuntime.backgroundReleaseAt)
    }

    /// A drop during the hold lets go of the strap rather than chasing it.
    func testADropDuringTheHoldAbandonsTheReconnect() async {
        let radio = FakeStrapRadio()
        let manager = liveManager(radio)
        manager.holdStrapForBackground(grace: 60)
        await sleepQuietly(50_000_000, context: "test: the hold starts waiting")

        manager.linkEvents.apply(.disconnected(deviceId: deviceId, loss: .connectionLost))

        let released = await waitForRelease(radio, within: 1)
        XCTAssertTrue(released, "the SDK kept chasing the strap in the background")
        XCTAssertNil(manager.linkRuntime.reconnectTargetId)
    }

    func testTheStrapIsLetGoOnceTheGraceRunsOut() async {
        let radio = FakeStrapRadio()
        let manager = liveManager(radio)

        manager.holdStrapForBackground(grace: 0.05)

        let released = await waitForRelease(radio, within: StrapLinkConstants.backgroundHoldCheckSec + 2)
        XCTAssertTrue(released, "the strap was kept past the grace")
        XCTAssertTrue(manager.linkRuntime.releasedForBackground)
        manager.strapReturnedToForeground()
        XCTAssertFalse(manager.linkRuntime.releasedForBackground)
    }

    func testTheGraceIsTwoAndAHalfMinutes() {
        XCTAssertEqual(StrapLinkConstants.backgroundGraceSec, 150)
    }
}
