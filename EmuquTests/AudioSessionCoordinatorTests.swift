import AVFoundation
@testable import Emuqu
import os
import XCTest

/// `AudioSessionCoordinator` reports a failed category apply to the claimant
/// and re-applies the live claims on the session's own recovery events, with
/// no timer.
final class AudioSessionCoordinatorTests: XCTestCase {
    private let insufficientPriority = AVAudioSession.ErrorCode.insufficientPriority.rawValue

    /// `setCategory` throwing `'!pri'` makes `claim` throw, and the failed
    /// claim is not held.
    func testFailedSetCategoryMakesClaimThrowAndHoldsNothing() {
        let (coordinator, session, _) = makeCoordinator()
        session.setFailure(code: insufficientPriority)
        XCTAssertThrowsError(try coordinator.claim(.voice, mode: .voiceRecord)) { error in
            let claimError = error as? AudioSessionClaimError
            XCTAssertEqual(claimError?.requested, .voiceRecord)
            XCTAssertEqual((claimError?.underlying as NSError?)?.code, self.insufficientPriority)
        }
        XCTAssertFalse(coordinator.hasActiveClaims(), "A failed claim is dropped")
    }

    /// A breathing guide whose playback claim fails switches its toggle back
    /// off and says why, instead of showing a voice that stays silent.
    @MainActor
    func testABreathingGuideThatCannotClaimPlaybackSwitchesBackOff() {
        let (coordinator, session, _) = makeCoordinator()
        session.setFailure(code: insufficientPriority)
        let guide = BreathingAudioManager(
            audioSession: { coordinator }, cueAudio: { AppDependencies.current.collection.backgroundAudioManager }
        )

        guide.isEnabled = true

        XCTAssertFalse(guide.isEnabled, "The toggle does not stay on over a silent guide")
        XCTAssertNotNil(guide.startFailure)
        XCTAssertFalse(coordinator.hasActiveClaims(), "The failed guide holds no claim")
    }

    /// A release whose re-apply fails is re-applied once when the
    /// interruption ends, and not again on a later end.
    func testFailedReleaseIsReappliedOnceAtInterruptionEnd() throws {
        let (coordinator, session, center) = makeCoordinator()
        try coordinator.claim(.voice, mode: .voiceRecord)
        try coordinator.claim(.workoutCue, mode: .playback)
        XCTAssertEqual(session.setCalls, 1, "Playback is satisfied by the record category")

        session.setFailure(code: insufficientPriority)
        coordinator.release(.voice)
        XCTAssertEqual(session.setCalls, 2)
        XCTAssertEqual(session.category, .playAndRecord, "The failed apply left the old category")

        session.setFailure(code: nil)
        postInterruptionEnd(on: center)
        XCTAssertEqual(session.setCalls, 3, "The interruption end re-applied the live claims")
        XCTAssertEqual(session.category, .playback)

        postInterruptionEnd(on: center)
        XCTAssertEqual(session.setCalls, 3, "Nothing left to re-apply")
    }

    /// An interruption end with nothing marked for re-apply sets nothing.
    func testInterruptionEndWithoutAFailureAppliesNothing() throws {
        let (coordinator, session, center) = makeCoordinator()
        try coordinator.claim(.breathingGuide, mode: .playback)
        session.overrideCategory(.soloAmbient)
        postInterruptionEnd(on: center)
        XCTAssertEqual(session.setCalls, 1)
    }

    /// A media-services reset puts the session back to its defaults, and the
    /// live claims are applied again.
    func testMediaServicesResetReappliesTheLiveClaims() throws {
        let (coordinator, session, center) = makeCoordinator()
        try coordinator.claim(.breathingGuide, mode: .playback)
        session.overrideCategory(.soloAmbient)
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        XCTAssertEqual(session.setCalls, 2)
        XCTAssertEqual(session.category, .playback)
        XCTAssertEqual(session.categoryOptions, [.mixWithOthers, .duckOthers])
    }

    /// Voice chat runs in `.voiceChat`, the mode with echo cancellation;
    /// dictation in `.measurement`. With both held, voice chat's mode wins,
    /// and releasing it goes back to dictation's.
    func testAConversationClaimPicksVoiceChatOverDictation() throws {
        let (coordinator, session, _) = makeCoordinator()
        try coordinator.claim(.dictation, mode: .voiceRecord)
        XCTAssertEqual(session.mode, .measurement)
        try coordinator.claim(.voice, mode: .conversation)
        XCTAssertEqual(session.category, .playAndRecord)
        XCTAssertEqual(session.mode, .voiceChat)
        coordinator.release(.voice)
        XCTAssertEqual(session.mode, .measurement)
    }

    private func makeCoordinator() -> (AudioSessionCoordinator, FakeCategorySession, NotificationCenter) {
        let session = FakeCategorySession()
        let center = NotificationCenter()
        let coordinator = AudioSessionCoordinator(session: { session }, notifications: center)
        return (coordinator, session, center)
    }

    /// The interruption end the coordinator listens for on this OS.
    private func postInterruptionEnd(on center: NotificationCenter) {
        if #available(iOS 27, *) {
            center.post(name: AVAudioSession.resumptionRecommendationNotification, object: nil)
        } else {
            let userInfo = [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
            center.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: userInfo)
        }
    }
}

/// A stand-in session that records `setCategory` calls and can fail them.
private final class FakeCategorySession: AudioCategorySession, Sendable {
    private struct State {
        var category: AVAudioSession.Category = .soloAmbient
        var options: AVAudioSession.CategoryOptions = []
        var mode: AVAudioSession.Mode = .default
        var failureCode: Int?
        var setCalls = 0
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var category: AVAudioSession.Category { state.withLockUnchecked { $0.category } }
    var categoryOptions: AVAudioSession.CategoryOptions { state.withLockUnchecked { $0.options } }
    var mode: AVAudioSession.Mode { state.withLockUnchecked { $0.mode } }
    var setCalls: Int { state.withLockUnchecked { $0.setCalls } }

    func setFailure(code: Int?) {
        state.withLockUnchecked { $0.failureCode = code }
    }

    /// What a media-services reset or another component does to the session.
    func overrideCategory(_ category: AVAudioSession.Category) {
        state.withLockUnchecked { $0.category = category; $0.options = [] }
    }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        let failureCode = state.withLockUnchecked { (state: inout State) -> Int? in
            state.setCalls += 1
            guard state.failureCode == nil else { return state.failureCode }
            state.category = category
            state.mode = mode
            state.options = options
            return nil
        }
        if let failureCode { throw NSError(domain: NSOSStatusErrorDomain, code: failureCode) }
    }
}
