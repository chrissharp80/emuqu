import Foundation

/// Section 10: the workout so far, copied from the recorder's live buffers
/// on the main actor (cheap: the arrays are copy-on-write), then turned into
/// the engine's input off it, by the same conversion as an archived workout.
struct VO2LiveSnapshot: Sendable {
    var session: HRVSession
    var fixes: [WorkoutTrackBackup.PersistedFix]
    var barometer: [WorkoutTrackBackup.PersistedBaro]
    var now: Date

    /// Nil for a sport the estimate does not read. An indoor workout never
    /// builds the location stack: only an already started one is read.
    @MainActor
    init?(recorder: WorkoutRecorder, now: Date) {
        guard var session = recorder.lifecycle.currentSession, var metadata = session.workoutMetadata,
              VO2ArchiveInput.activity(metadata) != nil else { return nil }
        metadata.samples = recorder.samplesView
        metadata.healthKitHROffsets = recorder.capture.wristHROffsets
        metadata.pauseSpans = WorkoutPauseSpan.spans(of: recorder.lifecycle.pauseTimeline)
        session.workoutMetadata = metadata
        session.endDate = now
        let location = recorder.sensors.startedLocation
        self.session = session
        fixes = location?.sensorFixes ?? []
        barometer = location?.sensorBarometer ?? []
        self.now = now
    }

    /// The engine's input; call it off the main actor.
    func input() -> VO2WorkoutInput? {
        var session = session
        let trace = WorkoutSensorTrace.recorded(fixes: fixes, barometer: barometer, start: session.startDate, end: now)
        session.workoutMetadata?.sensorTrace = trace
        guard case let .success(input) = VO2ArchiveInput.input(session, watchRoute: nil, streetHeights: nil) else { return nil }
        return input
    }
}
