@testable import Emuqu
import os
import XCTest

/// The start cue's speech (`StartCueSpeaker`) and the suspending cue
/// activation it waits on (`BackgroundAudioManager.activateCue()`).
final class StartCueSpeakerTests: XCTestCase {
    // MARK: - Timeliness

    func testACueIsSpokenUpToTheStaleLimitAndSkippedAfterIt() {
        XCTAssertTrue(StartCueSpeaker.isTimely(elapsed: 0))
        XCTAssertTrue(StartCueSpeaker.isTimely(elapsed: StartCueSpeaker.staleAfterSeconds))
        XCTAssertFalse(StartCueSpeaker.isTimely(elapsed: StartCueSpeaker.staleAfterSeconds + 0.01))
    }

    /// A cue already late when its voice is found claims nothing: no
    /// session is activated for a line that will not be spoken.
    func testALateCueClaimsNoSession() async {
        let session = GatedCueSession(gateOpen: true)
        let audio = BackgroundAudioManager(session: session, observesInterruptions: false)
        let speaker = StartCueSpeaker(audio: audio)
        let late = Date().addingTimeInterval(-(StartCueSpeaker.staleAfterSeconds + 1))
        await speaker.announce("Walk started", language: "en", requestedAt: late)
        audio.waitForPendingTransitions()
        XCTAssertEqual(session.claims, 0)
        XCTAssertFalse(audio.isRunning)
    }

    // MARK: - activateCue

    func testActivateCueClaimsAndActivatesBeforeReturningAToken() async throws {
        let session = GatedCueSession(gateOpen: true)
        let audio = BackgroundAudioManager(session: session, observesInterruptions: false)
        let begun = await audio.activateCue()
        let token = try XCTUnwrap(begun)
        XCTAssertEqual(session.claims, 1)
        XCTAssertTrue(session.isActive, "The session is up before the utterance is queued")
        XCTAssertTrue(audio.isRunning)
        audio.endCue(token)
        audio.waitForPendingTransitions()
        XCTAssertFalse(audio.isRunning)
    }

    func testActivateCueReturnsNilWhenTheClaimFails() async {
        let session = GatedCueSession(gateOpen: true, failsClaim: true)
        let audio = BackgroundAudioManager(session: session, observesInterruptions: false)
        let refused = await audio.activateCue()
        XCTAssertNil(refused, "A cue without the playback category is not spoken")
        XCTAssertFalse(audio.isRunning)
    }

    /// While the activation waits on the transition queue, the main actor
    /// keeps running: a caller on it suspends instead of holding the thread.
    @MainActor
    func testActivateCueDoesNotHoldTheMainActorWhileTheSessionActivates() async throws {
        let session = GatedCueSession(gateOpen: false)
        let audio = BackgroundAudioManager(session: session, observesInterruptions: false)
        let pending = Task { @MainActor in await audio.activateCue() }
        let mainActorRan = expectation(description: "the main actor ran another task")
        Task { @MainActor in mainActorRan.fulfill() }
        await fulfillment(of: [mainActorRan], timeout: TestTiming.s(1))
        XCTAssertFalse(session.isActive, "the activation is still waiting at the gate")
        session.openGate()
        let begun = await pending.value
        let token = try XCTUnwrap(begun)
        audio.endCue(token)
        audio.waitForPendingTransitions()
    }
}

/// A cue session whose activation waits until the test opens its gate.
private final class GatedCueSession: CueAudioSession {
    private struct State {
        var claims = 0
        var cueClaimed = false
        var active = false
    }

    /// Longest an activation waits for the gate, so a test whose caller is
    /// held on the same thread fails instead of hanging.
    private static let gateTimeoutSeconds: Double = 3

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let gate = DispatchSemaphore(value: 0)
    private let gateOpen: OSAllocatedUnfairLock<Bool>
    private let failsClaim: Bool

    init(gateOpen: Bool, failsClaim: Bool = false) {
        self.gateOpen = OSAllocatedUnfairLock(initialState: gateOpen)
        self.failsClaim = failsClaim
    }

    var claims: Int { state.withLock { $0.claims } }
    var isActive: Bool { state.withLock { $0.active } }

    func openGate() {
        gateOpen.withLock { $0 = true }
        gate.signal()
    }

    func claimCuePlayback() throws {
        if failsClaim { throw NSError(domain: NSOSStatusErrorDomain, code: 1) }
        state.withLock { $0.claims += 1; $0.cueClaimed = true }
    }

    func releaseCuePlayback() {
        state.withLock { $0.cueClaimed = false }
    }

    var hasActiveClaims: Bool { state.withLock { $0.cueClaimed } }

    func activate() throws {
        if !gateOpen.withLock({ $0 }) {
            _ = gate.wait(timeout: .now() + TestTiming.s(Self.gateTimeoutSeconds))
        }
        state.withLock { $0.active = true }
    }

    func deactivate() throws {
        state.withLock { $0.active = false }
    }
}
