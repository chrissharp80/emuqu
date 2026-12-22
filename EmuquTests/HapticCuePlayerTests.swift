@testable import Emuqu
import XCTest

/// Which haptic cues reach a pocket, and what the player builds for them.
@MainActor
final class HapticCuePlayerTests: XCTestCase {
    private let everyCue: [HapticCuePlayer.Cue] = [
        .workoutStarted, .readingComplete, .holdBegan, .holdBlocked, .holdCompleted, .holdCancelled, .stepAdvanced,
        .coachAlert(urgent: false), .coachAlert(urgent: true), .voiceChatStarted
    ]

    func testOnlyAStartedWorkoutAFinishedReadingAndACoachAlertVibrateInTheBackground() {
        let vibrating = everyCue.filter(\.vibratesInBackground)
        XCTAssertEqual(vibrating, [.workoutStarted, .readingComplete, .coachAlert(urgent: false), .coachAlert(urgent: true)])
    }

    /// A coach alert during a workout with the screen locked is felt through
    /// a pocket: the system vibration, once per alert.
    func testABackgroundCoachAlertVibrates() {
        var vibrations = 0
        let player = HapticCuePlayer(isActive: { false }, vibrate: { vibrations += 1 })
        player.play(.coachAlert(urgent: true))
        player.play(.coachAlert(urgent: false))
        XCTAssertEqual(vibrations, 2)
    }

    /// Voice chat's start is a light tap in the foreground, through the kept
    /// light generator, and nothing in the background.
    func testVoiceChatStartIsALightTapOnlyInTheForeground() {
        var vibrations = 0
        let background = HapticCuePlayer(isActive: { false }, vibrate: { vibrations += 1 })
        background.play(.voiceChatStarted)
        XCTAssertEqual(vibrations, 0)
        let foreground = HapticCuePlayer(isActive: { true }, vibrate: { vibrations += 1 })
        foreground.play(.voiceChatStarted)
        XCTAssertEqual(foreground.builtImpactStyles, [.light])
        XCTAssertEqual(vibrations, 0)
    }

    /// In the background a generator plays nothing, so a pocket cue is the
    /// system vibration, once, and no generator is built.
    func testABackgroundPocketCueVibratesOnceAndBuildsNoGenerator() {
        var vibrations = 0
        let player = HapticCuePlayer(isActive: { false }, vibrate: { vibrations += 1 })
        player.play(.readingComplete)
        XCTAssertEqual(vibrations, 1)
        XCTAssertTrue(player.builtImpactStyles.isEmpty)
    }

    func testABackgroundUICueDoesNothing() {
        var vibrations = 0
        let player = HapticCuePlayer(isActive: { false }, vibrate: { vibrations += 1 })
        player.play(.holdBegan)
        player.play(.stepAdvanced)
        XCTAssertEqual(vibrations, 0)
        XCTAssertTrue(player.builtImpactStyles.isEmpty)
    }

    /// In the foreground a cue plays through its generator, never the
    /// system vibration as well (a finished reading used to do both).
    func testAForegroundCueDoesNotAlsoVibrate() {
        var vibrations = 0
        let player = HapticCuePlayer(isActive: { true }, vibrate: { vibrations += 1 })
        player.play(.readingComplete)
        player.play(.holdBegan)
        XCTAssertEqual(vibrations, 0)
        XCTAssertEqual(player.builtImpactStyles, [.light])
    }

    /// One generator per impact style, kept and reused.
    func testAnImpactGeneratorIsBuiltOncePerStyle() {
        let player = HapticCuePlayer(isActive: { true }, vibrate: {})
        player.play(.holdBegan)
        player.play(.holdBegan)
        player.play(.stepAdvanced)
        XCTAssertEqual(player.builtImpactStyles, [.light, .medium])
    }
}
