// Workout commands to the Watch (start, stop, save state): sent on two channels,
// sendMessage plus a queued transferUserInfo, and held until the session activates.

import Combine
import Foundation
import os
import WatchConnectivity

@MainActor
extension WatchConnectivityBridge {
    /// Tell the Watch to start its own HKWorkoutSession for HR fallback during
    /// our iOS-driven workout.
    ///
    /// A sendMessage-only send gated on `isReachable` is not enough: if the
    /// Watch is briefly unreachable when iOS starts the workout (just
    /// woken, BLE renegotiating, app launching) the message vanishes —
    /// the Watch's HKWorkoutSession never starts, so the app drops
    /// out mid-workout and the user has to soft-restart. Uses the
    /// same dual-channel pattern as `stopWatchWorkoutSession`: fast
    /// `sendMessage` when reachable + queued `transferUserInfo` so the
    /// Watch eventually receives it. Watch's `apply()` is idempotent on
    /// duplicates.
    func startWatchWorkoutSession(sport: Sport) {
        sendDualChannel([
            MessageKey.type.rawValue: MessageType.startWorkout.rawValue,
            MessageKey.sport.rawValue: sport.rawValue,
            "ts": Date().timeIntervalSince1970
        ], label: "startWatchWorkoutSession")
    }

    /// Dual-channel stop. A `sendMessage`-only send gated on
    /// `session.isReachable` is not enough: if the Watch is briefly
    /// unreachable when iOS finalizes the workout (the user pocketed the
    /// phone, the IDS channel was mid-renegotiate, etc.) the stop message
    /// vanishes — the Watch keeps running its HKWorkoutSession AND the live
    /// screen, and the user has to force-quit the watch app.
    ///
    /// Two safeguards:
    ///   • Include `isRecording: false` in the payload. The Watch's `apply()`
    ///     already flips `isRecording = false` and trips `justCompleted = true`
    ///     on the true→false transition, so even if the `case "stopWorkout"`
    ///     arm is reached late / out-of-order, the UI returns to the Save &
    ///     Done screen immediately.
    ///   • Send via BOTH `sendMessage` (live, fast when reachable) AND
    ///     `transferUserInfo` (queued, persistent — Apple guarantees eventual
    ///     delivery once the Watch app wakes). Same belt-and-braces pattern
    ///     the strap-state push uses. The Watch's `apply()` is idempotent, so
    ///     the duplicate is harmless if both arrive.
    ///
    /// The stopped snapshot is cached so a Watch that relaunches
    /// AFTER the workout ended answers `requestCurrentState` with
    /// isRecording:false and shows the Start screen, rather than restoring a
    /// stale "recording" state from the last live tick.
    func stopWatchWorkoutSession() {
        liveWorkoutStartedAt = nil
        let payload: [String: any Sendable] = [
            MessageKey.type.rawValue: MessageType.stopWorkout.rawValue,
            MessageKey.isRecording.rawValue: false,
            "ts": Date().timeIntervalSince1970
        ]
        Self.cacheLiveState(payload)
        sendDualChannel(payload, label: "stopWatchWorkoutSession")
        // The context still held the last live tick, which said recording.
        wcQueue.async { self.updateLiveStateContextLocked(payload) }
    }

    /// Whether the workout that just ended was left unsaved as an accidental
    /// start (`WorkoutSaveOutcome.notArchived`), so the Watch's summary says
    /// so rather than offering Save & Done; false once it is saved from the
    /// iPhone. Dual-channel, like the stop it follows.
    func sendWorkoutSaveState(notSaved: Bool) {
        sendDualChannel([
            MessageKey.type.rawValue: MessageType.workoutSaveState.rawValue,
            Self.notSavedKey: notSaved,
            "ts": Date().timeIntervalSince1970
        ], label: "sendWorkoutSaveState")
    }

    /// The `workoutSaveState` field the Watch reads.
    nonisolated static let notSavedKey = "notSaved"

    /// Fast `sendMessage` when reachable plus a queued `transferUserInfo` that
    /// lands whenever the Watch app next wakes. Issued before the session has
    /// activated (activation waits for `boot()`), the command is held and
    /// sent once it has (`sendHeldDualChannelMessages`).
    func sendDualChannel(_ payload: [String: any Sendable], label: String) {
        wcQueue.async { [weak self] in
            guard let session = self?.session else { return }
            guard session.activationState == .activated else {
                Self.holdUntilActivated(payload, label: label)
                return
            }
            Self.sendDualChannelNow(payload, on: session, label: label)
        }
    }

    nonisolated private static func sendDualChannelNow(_ payload: [String: any Sendable], on session: WCSession, label: String) {
        guard session.isPaired, session.isWatchAppInstalled else { return }
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: logSendFailure(label))
        }
        transferLatestUserInfo(payload, on: session)
    }

    /// Dual-channel commands issued before activation, oldest first; the
    /// last eight at most (a session that never activates holds no more).
    nonisolated private static let heldUntilActivation = OSAllocatedUnfairLock<[[String: any Sendable]]>(initialState: [])

    nonisolated private static func holdUntilActivated(_ payload: [String: any Sendable], label: String) {
        debugLog("[WatchBridge] \(label) before WCSession activation — held until it activates")
        heldUntilActivation.withLock { held in
            held.append(payload)
            if held.count > 8 { held.removeFirst(held.count - 8) }
        }
    }

    /// Sends what `sendDualChannel` held, in order. Called when activation
    /// completes.
    nonisolated func sendHeldDualChannelMessages() {
        let held = Self.heldUntilActivation.withLock { held -> [[String: any Sendable]] in
            defer { held.removeAll() }
            return held
        }
        guard !held.isEmpty else { return }
        wcQueue.async { [weak self] in
            guard let session = self?.session else { return }
            for payload in held { Self.sendDualChannelNow(payload, on: session, label: "held") }
        }
    }

    nonisolated private static func logSendFailure(_ label: String) -> (Error) -> Void {
        { error in
            debugLog("[WatchBridge] \(label) sendMessage failed: \(error.localizedDescription) — transferUserInfo will follow", level: .warning)
        }
    }
}
