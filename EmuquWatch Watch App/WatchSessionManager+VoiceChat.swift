// The Watch's voice-chat trigger: the request to the iPhone, its reply and
// timeout, and the voice-chat state the iPhone pushes back.

import Foundation
import os
@preconcurrency import WatchConnectivity
import WatchKit

extension WatchSessionManager {
    /// Ask the iPhone to open / toggle the AI voice chat. Audio (mic, TTS)
    /// runs on the phone + AirPods; the Watch is only the remote trigger.
    /// Not sent when the phone isn't reachable — the tap means "now", and a
    /// short status line tells the user what happened.
    @MainActor
    func requestVoiceChatToggle() {
        guard WCSession.isSupported() else {
            statusLine = Self.phoneUnreachableStatus
            return
        }
        guard WCSession.default.isReachable else { return showControlStatus(Self.phoneUnreachableStatus) }
        // A duplicate tap is dropped rather than reported — the user does not
        // need telling they tapped twice; one trip is enough.
        guard !voiceChatRequestInFlight else {
            log.info("[WatchSession] voice-chat tap ignored — request already in flight")
            return
        }
        voiceChatRequestInFlight = true
        showControlStatus(String(localized: "Starting on iPhone…"))
        armVoiceChatTimeoutClear()
        log.info("[WatchSession] requesting startVoiceChat")
        let payload: [String: Any] = ["type": "startVoiceChat", "ts": Date().timeIntervalSince1970]
        sendLiveVoiceChatRequest(payload, on: WCSession.default)
    }

    /// `@Sendable` so neither handler inherits this type's main-actor
    /// isolation: WatchConnectivity calls them on its own queue, and an
    /// inherited isolation is asserted at entry — a trap, not a hop. Only
    /// decoded values cross into the main-actor task.
    private func sendLiveVoiceChatRequest(_ payload: [String: Any], on session: WCSession) {
        session.sendMessage(
            payload,
            replyHandler: { @Sendable [weak self] reply in
                let label = (reply["voiceChatState"] as? String) ?? "starting"
                let needsDisclaimer = reply["needsDisclaimer"] as? Bool == true
                let refusal = WatchSessionManager.voiceChatRefusalStatus(reply)
                Task { @MainActor in
                    self?.applyVoiceChatReply(stateLabel: label, needsDisclaimer: needsDisclaimer, refusal: refusal)
                }
            },
            errorHandler: { @Sendable [weak self] err in
                let message = err.localizedDescription
                Task { @MainActor in self?.failVoiceChatRequest(message: message) }
            }
        )
    }

    /// iOS replies synchronously confirming the toggle, so the Watch clears the
    /// pending state immediately instead of waiting out the timeout — the same
    /// contract the workout start/stop handlers use. A refusal (the iPhone's
    /// paywall would stop this user) is shown as the iPhone's reason, and
    /// voice chat is not reported as started.
    private func applyVoiceChatReply(stateLabel: String, needsDisclaimer: Bool, refusal: String?) {
        guard !needsDisclaimer else { return voiceChatNeedsDisclaimer() }
        if let refusal {
            clearVoiceChatPending()
            return showControlStatus(refusal)
        }
        voiceChatStateLabel = stateLabel
        clearVoiceChatPending()
        let word = Self.voiceChatStateWord(stateLabel) ?? String(localized: "Off")
        showControlStatus(String(localized: "Voice chat on iPhone: \(word)"))
    }

    /// The iPhone has not shown its AI disclaimer yet, which only it can do.
    private func voiceChatNeedsDisclaimer() {
        clearVoiceChatPending()
        showControlStatus(String(localized: "Open Emuqu on your iPhone once to turn on voice chat."))
    }

    private func failVoiceChatRequest(message: String) {
        clearVoiceChatPending()
        showControlStatus(String(localized: "Couldn't reach iPhone: \(message)"))
    }

    private func clearVoiceChatPending() {
        voiceChatRequestInFlight = false
        voiceChatTimeoutTask?.cancel()
        voiceChatTimeoutTask = nil
    }

    /// Clears the voice-chat in-flight flag if iOS hasn't confirmed
    /// within 10 s. Prevents the Watch button from being permanently
    /// disabled when the iOS-side reply gets dropped (background death,
    /// suspended app, transferUserInfo deferred-delivery race).
    @MainActor
    private func armVoiceChatTimeoutClear() {
        voiceChatTimeoutTask?.cancel()
        voiceChatTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.voiceChatRequestInFlight {
                self.voiceChatRequestInFlight = false
                self.showControlStatus(String(localized: "Tap again — iPhone didn't acknowledge"))
            }
        }
    }

    // iOS pushes the voice-chat lifecycle state under
    // `voiceChatState` (idle/starting/listening/thinking/speaking).
    // Update both the label and the in-flight flag so the Watch UI
    // mirrors the conversation state without polling.
    func applyVoiceChatState(_ update: WatchMessageDecoding.StateUpdate) {
        guard let vState = update.voiceChatStateLabel else { return }
        voiceChatStateLabel = vState
        guard WatchMessageDecoding.clearsVoiceChatRequest(update: update),
              voiceChatRequestInFlight else { return }
        voiceChatRequestInFlight = false
        voiceChatTimeoutTask?.cancel()
        voiceChatTimeoutTask = nil
    }
}
