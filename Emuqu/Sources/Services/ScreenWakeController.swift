import UIKit

/// The one owner of the idle timer and of a screen-brightness override.
///
/// Keep-awake is counted: each flow that needs the screen on takes a `Hold`
/// and gives it back, and auto-lock stays off while any hold is out. A flow
/// that leaves therefore never turns auto-lock back on under another flow
/// still running (Apple: set `isIdleTimerDisabled` "only if necessary and
/// … reset it to false when the need no longer exists").
///
/// The brightness override remembers the brightness it replaced and puts it
/// back. The screen is the one showing the app, found through its window
/// scene, as Apple asks in place of the deprecated `UIScreen.main`.
@MainActor
final class ScreenWakeController {
    /// One flow's claim on keeping the screen on.
    struct Hold: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    /// Each hold out, with the reason it was taken (logged).
    private var holds: [UInt64: String] = [:]
    private var lastHoldID: UInt64 = 0
    /// The brightness the first override replaced, until it is restored.
    private var replacedBrightness: CGFloat?
    private let setIdleTimerDisabled: @MainActor (Bool) -> Void
    private let screen: @MainActor () -> UIScreen?

    init(
        setIdleTimerDisabled: @escaping @MainActor (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 },
        screen: @escaping @MainActor () -> UIScreen? = { UIApplication.activeKeyWindow?.windowScene?.screen }
    ) {
        self.setIdleTimerDisabled = setIdleTimerDisabled
        self.screen = screen
    }

    /// True while any flow holds the screen on.
    var isHeld: Bool { !holds.isEmpty }

    /// Keeps the screen on until the returned hold is released. `reason`
    /// names the flow in the log.
    func keepAwake(reason: String) -> Hold {
        lastHoldID += 1
        holds[lastHoldID] = reason
        if holds.count == 1 { setIdleTimerDisabled(true) }
        debugLog("[ScreenWake] hold \(lastHoldID) taken: \(reason) (\(holds.count) held)", level: .info)
        return Hold(id: lastHoldID)
    }

    /// Gives back one hold; the last one out turns auto-lock back on. A hold
    /// already given back does nothing.
    func release(_ hold: Hold) {
        guard let reason = holds.removeValue(forKey: hold.id) else { return }
        if holds.isEmpty { setIdleTimerDisabled(false) }
        debugLog("[ScreenWake] hold \(hold.id) released: \(reason) (\(holds.count) held)", level: .info)
    }

    /// The brightness of the screen showing the app, or nil with no scene.
    var brightness: CGFloat? { screen()?.brightness }

    /// Sets the screen's brightness, remembering the value the first
    /// override replaced.
    func overrideBrightness(_ value: CGFloat) {
        guard let screen = screen() else { return }
        if replacedBrightness == nil { replacedBrightness = screen.brightness }
        screen.brightness = value
    }

    /// Puts back the brightness the override replaced, if one is in force.
    func restoreBrightness() {
        guard let replaced = replacedBrightness else { return }
        screen()?.brightness = replaced
        replacedBrightness = nil
    }
}
