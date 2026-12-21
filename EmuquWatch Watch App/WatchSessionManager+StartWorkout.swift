// Starting a workout from the Watch: the request to the iPhone, its in-flight
// flag and the timeout that clears it.

import Foundation
import os
import WatchConnectivity
import WatchKit

extension WatchSessionManager {
    /// Ask the iPhone to start a workout. Uses the reply-handler contract
    /// so the iPhone's real error ("Strap not connected", "Already
    /// recording") surfaces back on the wrist instead of silent optimism.
    /// Never queued: a start acted on later is not what the user tapped for.
    @MainActor
    func requestStartWorkout(sportRaw: String, targetZone: Int? = nil) {
        guard WCSession.isSupported(), WCSession.default.isReachable else {
            return showControlStatus(Self.phoneUnreachableStatus)
        }
        guard beginStartWorkoutRequest() else { return }
        var payload: [String: Any] = ["type": "startWorkoutFromWatch", "sport": sportRaw]
        if let targetZone { payload["targetZone"] = targetZone }
        sendControlMessage(
            payload: payload,
            pendingStatus: String(localized: "Starting on iPhone…"),
            successStatus: String(localized: "Workout started")
        )
    }

    /// De-dupe rapid taps. Nothing visibly changes for several seconds after
    /// Start, so a user taps it again; the in-flight gate plus the visual
    /// "Starting…" overlay on the Start screen keeps the extra taps from
    /// doing anything (and from queuing duplicate workouts). False when a
    /// request is already in flight.
    @MainActor
    private func beginStartWorkoutRequest() -> Bool {
        guard !startWorkoutRequestInFlight else {
            log.info("[WatchSession] start-workout tap ignored — request already in flight")
            return false
        }
        startWorkoutRequestInFlight = true
        armStartWorkoutTimeoutClear()
        return true
    }

    /// Same shape as `armVoiceChatTimeoutClear` — bounded fallback so
    /// the Start button isn't permanently disabled if iOS never confirms.
    @MainActor
    private func armStartWorkoutTimeoutClear() {
        startWorkoutTimeoutTask?.cancel()
        startWorkoutTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.startWorkoutRequestInFlight, !self.isRecording {
                self.startWorkoutRequestInFlight = false
                self.showControlStatus(String(localized: "Tap again — iPhone didn't acknowledge"))
            }
        }
    }

    /// Clear the Watch's "Starting…" overlay the moment iOS
    /// confirms recording is live. Prevents a stale-spinner edge case if the
    /// user crosses back to the Start screen before the 10 s timeout fires.
    func clearStartWorkoutRequest() {
        guard startWorkoutRequestInFlight else { return }
        startWorkoutRequestInFlight = false
        startWorkoutTimeoutTask?.cancel()
        startWorkoutTimeoutTask = nil
    }
}
