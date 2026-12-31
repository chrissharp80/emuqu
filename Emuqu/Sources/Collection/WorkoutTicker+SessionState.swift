import Foundation

// The live snapshot's session state: pause, the rowing erg's strokes and
// the spoken coach's recent cues.
extension WorkoutTicker {
    /// Whether the workout is paused, the erg's stroke data on a row, and
    /// what the spoken coach said lately.
    func withSessionState(_ snapshot: AssistantContext.LiveWorkoutSnapshot, sport: Sport) -> AssistantContext.LiveWorkoutSnapshot {
        var snapshot = snapshot
        snapshot.workoutPaused = lifecycle.isPaused
        snapshot.workoutAutoPaused = lifecycle.autoPaused
        if sport == .row {
            let erg = services.concept2Manager
            snapshot.ergStrokeRateSPM = erg.currentStrokeRateSPM()
            snapshot.ergStrokeCount = erg.strokeCount
            snapshot.ergDragFactor = erg.dragFactor
        }
        snapshot.recentCoachCues = voiceCoach.recentCoachCues()
        return snapshot
    }
}
