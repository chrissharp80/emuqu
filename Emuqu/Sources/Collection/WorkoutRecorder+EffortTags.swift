import Foundation

// The surface, pack and poles chosen on the start screen.

extension WorkoutRecorder {
    /// Puts the tags chosen at the start on the workout being recorded; they
    /// are saved with it at Stop and kept in the crash backup until then.
    /// Only for a walk, hike or run; tags with nothing answered store nothing.
    func applyEffortTags(_ tags: WorkoutEffortTags) {
        guard let session = lifecycle.currentSession, session.workoutMetadata?.sport.takesEffortTags == true else { return }
        let kept = tags.isEmpty ? nil : tags
        lifecycle.currentSession?.workoutMetadata?.effortTags = kept
        services.workoutTrackBackup.recordEffortTags(kept, sessionId: session.id)
    }
}
