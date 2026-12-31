import Foundation
import os

/// One flow's hold on strap transfers, from `beginTransfer()` to
/// `endTransfer(_:)`. A Cancel marks the one transfer the user is looking
/// at (`StrapRecordingCoordinator.cancel(_:)`): the download whose progress
/// the Record screen shows, or the morning download the Skip ends. Another
/// flow's transfer, an unattended morning download say, is left running.
/// Beginning another never clears a mark, so a Cancel tapped during one flow
/// is not undone by the next flow, or the next item of the same flow,
/// starting.
final class StrapTransfer: Sendable, Identifiable {
    private struct State {
        var cancelled = false
        /// Ends the phase this transfer is running now (`runBounded`).
        var runningPhase: (@Sendable () -> Void)?
    }

    let id = UUID()
    private let state = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    /// Marks the transfer and ends the phase it is running, so a call the
    /// strap never answers ends at once.
    func cancel() {
        let phase = state.withLock { current -> (@Sendable () -> Void)? in
            current.cancelled = true
            return current.runningPhase
        }
        phase?()
    }

    /// The phase now running, which a Cancel ends; nil once it finished.
    func setRunningPhase(_ cancel: (@Sendable () -> Void)?) {
        state.withLock { $0.runningPhase = cancel }
    }
}
