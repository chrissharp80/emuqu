// Switches the Fitness tab between its recording and default bodies on the
// recorder's phase.

import Charts
import CoreLocation
import MapKit
import SwiftUI

// MARK: - PhaseObservingStateBody
//
// The body wrapper that switches on `recorder.lifecycle.phase`.
//
// WorkoutRecorder and WorkoutLifecycle are both `@Observable`, so the phase
// read is tracked wherever it happens; keeping the switch in this small view
// means a phase flip re-evaluates only this body, not the whole tab.
//
// Generic over the two body builders so the parent's @State + @Environment
// captured by the trailing closures aren't lost (as they would be through
// AnyView).
struct PhaseObservingStateBody<Recording: View, Default: View>: View {
    let recorder: WorkoutRecorder
    var lifecycle: WorkoutLifecycle
    let recordingBody: (WorkoutRecorder) -> Recording
    let defaultBody: () -> Default

    init(
        recorder: WorkoutRecorder,
        @ViewBuilder recordingBody: @escaping (WorkoutRecorder) -> Recording,
        @ViewBuilder defaultBody: @escaping () -> Default
    ) {
        self.recorder = recorder
        // Observe the lifecycle directly — phase changes will now
        // invalidate this view's body and immediately switch
        // recording/idle.
        lifecycle = recorder.lifecycle
        self.recordingBody = recordingBody
        self.defaultBody = defaultBody
    }

    var body: some View {
        switch lifecycle.phase {
        case .recording, .finalizing:
            recordingBody(recorder)
        case .idle, .finished, .failed:
            defaultBody()
        }
    }
}
