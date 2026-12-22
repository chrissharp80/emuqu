// The app-wide holder of the workout recorder, shared by the Fitness tab
// and the Watch's workout handlers.

import Charts
import CoreLocation
import MapKit
import SwiftUI

// MARK: - Recorder Box
//
// @State requires a parameterless init, but WorkoutRecorder needs a
// RecordingCore. This tiny holder lets the tab bind the recorder once the
// environment is available, while still owning its lifecycle.
@MainActor
/// `final` with a shared
/// instance so the Watch's handlers (`WatchWorkoutControl`, installed
/// before the first scene) and the FitnessTabView both reference the SAME
/// recorder. Tied to the FitnessTabView's lifecycle, a Watch "Start Workout"
/// would work only if the user had opened the iPhone Fitness tab at least
/// once in the current app session. `WatchWorkoutControl` binds the recorder
/// when a Watch start arrives, so the Watch can start a workout cold.
@Observable
final class RecorderBox {
    var recorder: WorkoutRecorder?
    /// What the recorder it binds is handed.
    private let services: WorkoutServices

    init(services: WorkoutServices) {
        self.services = services
    }

    func bind(core: RecordingCore, conversation: VoiceConversationController) {
        guard recorder == nil else { return }
        recorder = WorkoutRecorder(core: core, conversation: conversation, services: services)
    }
}
