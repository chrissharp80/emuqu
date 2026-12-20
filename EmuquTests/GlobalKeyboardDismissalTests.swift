@testable import Emuqu
import UIKit
import XCTest

/// The tap-to-dismiss recognizer reaches a window that becomes key after
/// `install()`, with no clock: the key-window observer is registered first.
@MainActor
final class GlobalKeyboardDismissalTests: XCTestCase {
    func testAWindowThatBecomesKeyAfterInstallGetsTheRecognizer() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first { $0.isKeyWindow }
        let dismissal = GlobalKeyboardDismissal()
        dismissal.install()
        let window = UIWindow(windowScene: scene)
        addTeardownBlock { @MainActor in
            window.isHidden = true
            previousKey?.makeKey()
        }

        window.makeKeyAndVisible()

        XCTAssertTrue(dismissal.isAttached(to: window))
    }

    func testInstallingTwiceAttachesOneRecognizer() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKey = scene.windows.first { $0.isKeyWindow }
        let dismissal = GlobalKeyboardDismissal()
        let window = UIWindow(windowScene: scene)
        addTeardownBlock { @MainActor in
            window.isHidden = true
            previousKey?.makeKey()
        }
        window.makeKeyAndVisible()

        dismissal.install()
        dismissal.install()

        XCTAssertEqual((window.gestureRecognizers ?? []).filter { $0.delegate === dismissal }.count, 1)
    }
}
