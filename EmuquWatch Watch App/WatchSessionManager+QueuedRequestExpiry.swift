// How long a queued control request stays actionable, and the stamp the
// iPhone checks before acting on one.

import Foundation

extension WatchSessionManager {
    /// How long a queued control request stays actionable. A tap meant "now":
    /// a pause, resume or start acted on hours later, when the iPhone next
    /// wakes, is not what the user asked for.
    static let queuedRequestLifetime: TimeInterval = 60

    /// How long a queued End stays actionable. Not "now" like the others: an
    /// End tapped while the iPhone is unreachable has already ended the
    /// Watch's own session (`WatchWorkoutManager.noteWristStop`), so an End
    /// that expired would leave the iPhone recording a workout the user
    /// ended. The iPhone refuses an End stamped before its current workout
    /// began, so a late one cannot end the next workout.
    static let queuedStopLifetime: TimeInterval = 12 * 60 * 60

    /// Adds `expiresAt` (seconds since 1970) for the iPhone to check before
    /// acting on a queued request.
    static func withQueueExpiry(_ payload: [String: Any]) -> [String: Any] {
        let isStop = payload["type"] as? String == WatchMessageDecoding.stopIntentType
        var stamped = payload
        stamped["expiresAt"] = Date()
            .addingTimeInterval(isStop ? queuedStopLifetime : queuedRequestLifetime)
            .timeIntervalSince1970
        return stamped
    }
}
