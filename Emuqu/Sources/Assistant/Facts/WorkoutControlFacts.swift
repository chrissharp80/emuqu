import Foundation

// Controls for the workout being recorded, when the user asks the coach mid-
// workout: pause, resume, mute or unmute the spoken coach, add an alert in
// their own words ("keep my heart rate under 150", "tell me at 5 miles") or
// clear the alerts. Each goes through the paths the app's own controls use:
// pause and resume as the Watch's buttons do (`pauseFromWatch`), alerts
// through the parser the pre-workout alert field uses
// (`WorkoutThreshold.parsePlainText`). Starting, stopping and discarding a
// workout stay the user's own taps.
struct WorkoutControlNamespace: FactNamespaceResolver {
    let namespace = "workout"
    let services: FactServices

    var entries: [FactEntry] {
        [workoutControlEntry]
    }

    private var workoutControlEntry: FactEntry {
        .action(
            key: "workout.control",
            description: """
            [ACTION] Controls the workout being recorded, ONLY when the user asks for it in this turn. `do`: 'pause', 'resume', 'mute_coach' (the spoken coach stops talking for \
            this workout), 'unmute_coach', 'add_alert' (with `alert`, the user's own words: 'keep my heart rate under 150', 'tell me when I hit 5 miles', 'warn me above 250 watts', \
            'tell me at 45 minutes'), 'clear_alerts'. Returns what was done; tell the user in a few words. Starting, stopping or discarding a workout is the user's own tap: \
            never claim to have done it.
            """,
            parameters: [
                ActionParam("do", "'pause', 'resume', 'mute_coach', 'unmute_coach', 'add_alert' or 'clear_alerts'"),
                ActionParam("alert", "For add_alert: the user's words for the alert", required: false)
            ]
        ) { args in MainActor.assumeIsolated { workoutControl(args) } }
    }

    @MainActor
    private func workoutControl(_ args: [String: String]) -> FactValue {
        guard let recorder = services.recorderBox.recorder, case .recording = recorder.lifecycle.phase else {
            return .missing(reason: .notRecorded, detail: "no workout is being recorded")
        }
        switch args["do"]?.lowercased() {
        case "pause": return Self.pause(recorder)
        case "resume": return Self.resume(recorder)
        case "mute_coach": return Self.mute(recorder, true)
        case "unmute_coach": return Self.mute(recorder, false)
        case "add_alert": return Self.addAlert(args["alert"], to: recorder)
        case "clear_alerts":
            recorder.coaching.thresholds = WorkoutThresholdWatch()
            return .record(["done": .string("cleared every alert for this workout")])
        default:
            return .missing(reason: .invalidParameter, detail: "`do` must be pause, resume, mute_coach, unmute_coach, add_alert or clear_alerts")
        }
    }

    @MainActor
    private static func pause(_ recorder: WorkoutRecorder) -> FactValue {
        guard !recorder.lifecycle.isPaused else { return .record(["done": .string("the workout was already paused")]) }
        recorder.pauseFromWatch(tappedAt: nil)
        return .record(["done": .string("paused the workout"), "paused": .boolean(recorder.lifecycle.isPaused)])
    }

    @MainActor
    private static func resume(_ recorder: WorkoutRecorder) -> FactValue {
        guard recorder.lifecycle.isPaused else { return .record(["done": .string("the workout was not paused")]) }
        recorder.resumeFromWatch(tappedAt: nil)
        return .record(["done": .string("resumed the workout"), "paused": .boolean(recorder.lifecycle.isPaused)])
    }

    @MainActor
    private static func mute(_ recorder: WorkoutRecorder, _ muted: Bool) -> FactValue {
        recorder.voiceCoach.isMuted = muted
        return .record(["done": .string(muted ? "muted the spoken coach for this workout" : "the spoken coach is talking again")])
    }

    /// The alert the user said, read by the pre-workout alert parser and
    /// added beside the workout's other alerts.
    @MainActor
    private static func addAlert(_ text: String?, to recorder: WorkoutRecorder) -> FactValue {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .missing(reason: .invalidParameter, detail: "add_alert needs `alert`, the user's words for it")
        }
        guard let alert = WorkoutThreshold.parsePlainText(text) else {
            return .missing(reason: .invalidParameter, detail: "couldn't read '\(text)' as an alert; it understands heart rate, power, elevation, grade, time and distance, e.g. 'keep my heart rate under 150'")
        }
        recorder.coaching.thresholds.add(alert)
        return .record([
            "done": .string("added the alert"), "alert": .string(text), "metric": .string(alert.metric.rawValue),
            "condition": .string(alert.condition == .greaterThan ? "above" : "below"), "value": .double(alert.value)
        ])
    }
}
