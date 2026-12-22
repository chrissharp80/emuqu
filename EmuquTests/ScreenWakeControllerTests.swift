@testable import Emuqu
import XCTest

/// Keep-awake is counted: auto-lock comes back only when the last flow
/// holding the screen on lets go, never under a flow still running.
@MainActor
final class ScreenWakeControllerTests: XCTestCase {
    private var idleTimerDisabled: [Bool] = []

    private func makeController() -> ScreenWakeController {
        ScreenWakeController(setIdleTimerDisabled: { [weak self] in self?.idleTimerDisabled.append($0) }, screen: { nil })
    }

    func testAutoLockStaysOffUntilTheLastHoldIsReleased() {
        let controller = makeController()
        let getMeBack = controller.keepAwake(reason: "Get Me Back")
        let download = controller.keepAwake(reason: "strap download")

        controller.release(getMeBack)
        XCTAssertEqual(idleTimerDisabled, [true], "closing Get Me Back must not turn auto-lock on under a running download")
        XCTAssertTrue(controller.isHeld)

        controller.release(download)
        XCTAssertEqual(idleTimerDisabled, [true, false])
        XCTAssertFalse(controller.isHeld)
    }

    func testReleasingAHoldTwiceKeepsTheOtherHold() {
        let controller = makeController()
        let first = controller.keepAwake(reason: "first")
        _ = controller.keepAwake(reason: "second")

        controller.release(first)
        controller.release(first)

        XCTAssertEqual(idleTimerDisabled, [true])
        XCTAssertTrue(controller.isHeld)
    }

    func testAHoldTakenAfterAllWereReleasedTurnsAutoLockOffAgain() {
        let controller = makeController()
        controller.release(controller.keepAwake(reason: "first"))

        _ = controller.keepAwake(reason: "second")

        XCTAssertEqual(idleTimerDisabled, [true, false, true])
    }

    func testBrightnessWithNoSceneIsLeftAlone() {
        let controller = makeController()

        controller.overrideBrightness(0.2)
        controller.restoreBrightness()

        XCTAssertNil(controller.brightness)
    }
}
