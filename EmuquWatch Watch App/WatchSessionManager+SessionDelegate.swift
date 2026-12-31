// The WCSession delegate: activation, reachability and the three message
// callbacks, each decoding off the main actor before it hops.

import Foundation
import os
@preconcurrency import WatchConnectivity
import WatchKit

extension WatchSessionManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let state = activationState.rawValue
        let errDesc = error?.localizedDescription ?? "none"
        let activated = activationState == .activated
        let reachable = session.isReachable
        Task { @MainActor in
            self.log.info("[WatchSession] activationDidComplete state=\(state) error=\(errDesc)")
            self.isActivated = activated
            self.isReachable = reachable
            if activated { self.advertiseLiveStateReply() }
            self.applyActivation(activated: activated, reachable: reachable)
        }
    }

    /// Puts the reply-support key (`liveStateReplyKey`) into the context the
    /// iPhone reads, keeping any queued request already there. The key stays
    /// in `applicationContext` once written, so later launches write nothing.
    @MainActor
    private func advertiseLiveStateReply() {
        let session = WCSession.default
        guard session.applicationContext[Self.liveStateReplyKey] as? Bool != true else { return }
        do {
            try session.updateApplicationContext(Self.withLiveStateReplySupport(session.applicationContext))
            log.info("[WatchSession] advertised live-state reply support")
        } catch {
            log.error("[WatchSession] couldn't advertise live-state reply support: \(error.localizedDescription)")
        }
    }

    /// Activated and reachable pulls the current state at once, so a relaunch
    /// mid-workout restores the live session instead of offering to start a new
    /// one, and asks for the iPhone's strap state: `phoneStrapConnected` starts
    /// false each launch, and in display-only mode it is the Watch's only strap
    /// signal (`applyStrapState`), which iOS otherwise pushes only on a change.
    @MainActor
    private func applyActivation(activated: Bool, reachable: Bool) {
        guard activated else {
            statusLine = String(localized: "Activation failed")
            return
        }
        guard reachable else {
            statusLine = String(localized: "Waiting for iPhone…")
            return
        }
        requestCurrentStateFromPhone()
        requestStrapStateFromPhone()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.applyReachability(reachable) }
    }

    /// Unreachable replaces a "Connected to iPhone" line, unless the answer
    /// to a tap still holds the line. Reachable again (phone woke, app
    /// foregrounded, IDS re-established) re-pulls the current state, so a
    /// mid-workout reconnect restores the live session, and the strap state,
    /// which may have changed while the phone was out of reach.
    @MainActor
    private func applyReachability(_ reachable: Bool) {
        log.info("[WatchSession] reachability changed → \(reachable)")
        isReachable = reachable
        guard reachable else {
            if Date() >= statusHeldUntil { statusLine = Self.phoneUnreachableStatus }
            return
        }
        requestCurrentStateFromPhone()
        requestStrapStateFromPhone()
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let snapshot = InboundMessage(applicationContext)
        Task { @MainActor in self.apply(snapshot) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let snapshot = InboundMessage(message)
        Task { @MainActor in self.apply(snapshot) }
    }

    /// The iPhone sends live state with a reply handler once this build has
    /// advertised `liveStateReplyKey`. The empty reply goes back at once: it
    /// is the iPhone's signal that the send arrived, so it can send the next.
    nonisolated func session(
        _ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void
    ) {
        replyHandler([:])
        let snapshot = InboundMessage(message)
        Task { @MainActor in self.apply(snapshot) }
    }

    /// Handle the `transferUserInfo` channel — iOS's
    /// reliable fallback for `sendMessage` when the live channel keeps
    /// timing out (`WCErrorCodeMessageReplyTimedOut`). Routes through the
    /// same `apply` so strap state / live state / any future message
    /// type lands uniformly regardless of which transport got there.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let snapshot = InboundMessage(userInfo)
        Task { @MainActor in self.apply(snapshot) }
    }
}
