import Foundation

/// What a launch modal reports to the app root, which owns `activeModal`.
enum LaunchModalEvent {
    /// The trial reminder's "Unlock Now".
    case trialUnlockTapped
}

/// Which launch modal follows which: pure, so the root applies it and a test
/// can read it.
enum LaunchModalFlow {
    /// The modal after `event` while `modal` is on screen. "Unlock Now" on the
    /// trial reminder swaps it for the paywall in one step: `fullScreenCover(item:)`
    /// dismisses the current cover and presents the new one when the item
    /// changes, so no in-between nil is written. Any other pairing leaves
    /// `modal` as it is.
    static func next(after event: LaunchModalEvent, from modal: LaunchModal?) -> LaunchModal? {
        switch (event, modal) {
        case (.trialUnlockTapped, .trialReminder?): return .paywall
        default: return modal
        }
    }

    /// The launch gate stops at the paywall or the trial reminder before it
    /// checks for an interrupted recording, and the check holds its alert
    /// while the score-architecture disclosure is on screen, so that check
    /// runs once the gate closes instead: when any of those is dismissed with
    /// nothing after it.
    static func runsInterruptedCheck(from oldModal: LaunchModal?, to newModal: LaunchModal?) -> Bool {
        guard newModal == nil, let oldModal else { return false }
        return [.paywall, .trialReminder, .scoreArchitectureChange].contains(oldModal)
    }
}
