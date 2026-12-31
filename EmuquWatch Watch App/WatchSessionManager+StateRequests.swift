// Asking the iPhone for its current live snapshot and strap state, when the
// Watch activates, regains reachability or relaunches mid-workout.

import Foundation
import os
@preconcurrency import WatchConnectivity
import WatchKit

extension WatchSessionManager {
    /// Ask the iPhone for the current live snapshot right now. Fired when
    /// the Watch's WCSession activates or regains reachability — critically
    /// after the app relaunches MID-WORKOUT (screen-dark suspension, or a
    /// watchOS reclaim). The iPhone's reply IS the live-state payload, so
    /// feeding it back through `apply()` restores `isRecording` / HR / sport
    /// in one shot and the UI jumps straight to the live screen instead of
    /// offering to start a brand-new workout. No-op when the phone isn't
    /// reachable; `sessionReachabilityDidChange` calls it again when the
    /// phone comes back. The Watch does not restore from its stored
    /// `receivedApplicationContext`: the iPhone's last tick can linger there
    /// after a stop sent over the live channel, and would show a finished
    /// workout as recording.
    ///
    /// One request at a time. A launch asks from three places at once
    /// (activation, the root view appearing, the scene becoming active), and
    /// each would otherwise be its own round trip whose reply is applied
    /// again; a request already in flight answers them all.
    @MainActor
    func requestCurrentStateFromPhone() {
        guard WCSession.isSupported(), !currentStateRequestInFlight else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        currentStateRequestInFlight = true
        sendCurrentStateRequest(on: session)
    }

    /// `@Sendable` handlers (see `sendLiveVoiceChatRequest`); either one ends
    /// the in-flight request.
    private func sendCurrentStateRequest(on session: WCSession) {
        let payload: [String: Any] = ["type": "requestCurrentState", "ts": Date().timeIntervalSince1970]
        session.sendMessage(
            payload,
            replyHandler: { @Sendable [weak self] reply in
                let decoded = InboundMessage(reply)
                Task { @MainActor in self?.finishCurrentStateRequest(decoded) }
            },
            errorHandler: { @Sendable [weak self] err in
                let message = err.localizedDescription
                Task { @MainActor in
                    self?.currentStateRequestInFlight = false
                    self?.log.info("[WatchSession] requestCurrentState failed: \(message)")
                }
            }
        )
    }

    private func finishCurrentStateRequest(_ reply: InboundMessage) {
        currentStateRequestInFlight = false
        apply(reply)
    }

    /// Ask the iPhone to push its strap state now (`requestStrapState`). iOS
    /// pushes it on its own only when its WCSession activates and when the
    /// strap changes, so a Watch that relaunched, or was out of reach for a
    /// change, would otherwise show "no strap" until the next change.
    /// No reply: iOS answers with an ordinary `strapState` push, applied in
    /// `apply`. No-op when the phone isn't reachable; reachability coming back
    /// asks again.
    @MainActor
    func requestStrapStateFromPhone() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        let payload: [String: Any] = ["type": "requestStrapState", "ts": Date().timeIntervalSince1970]
        session.sendMessage(payload, replyHandler: nil) { @Sendable [weak self] err in
            let message = err.localizedDescription
            Task { @MainActor in self?.log.info("[WatchSession] requestStrapState failed: \(message)") }
        }
    }
}
