import Foundation

// Controls for the workout being recorded, when the user asks the coach mid-
// workout: pause, resume, mute or unmute the spoken coach, add an alert in
// their own words ("keep my heart rate under 150", "tell me at 5 miles") or
// clear the alerts. Each goes through the paths the app's own controls use:
// pause and resume as the Watch's buttons do (`pauseFromWatch`), alerts
// through the parser the pre-workout alert field uses
// (`WorkoutThreshold.parsePlainText`). Muting the coach (which silences the
// alerts too), adding an alert and clearing them ask the user first
// (`DestructiveActionContext.gate`): a road name or a web result can steer the
// model mid-run. Starting, stopping and discarding a workout stay the user's
// own taps.
struct WorkoutControlNamespace: FactNamespaceResolver {
    let namespace = "workout"
    let services: FactServices

    var entries: [FactEntry] {
        [workoutControlEntry]
    }

    /// What each operation may change, and whether the user confirms it first.
    private static let workoutControlWrites: ActionWritePolicy = .byOperation(selector: "do", [
        "pause": .unconfirmed(reason: "pauses the recording; nothing is lost, and the user resumes with one tap"),
        "resume": .unconfirmed(reason: "resumes a paused recording; the user pauses it again with one tap"),
        "mute_coach": .confirmed,
        "unmute_coach": .unconfirmed(reason: "turns the spoken coach back on, the way every workout starts"),
        "add_alert": .confirmed,
        "clear_alerts": .confirmed
    ])

    private var workoutControlEntry: FactEntry {
        .action(
            key: "workout.control",
            description: """
            [ACTION] Controls the workout being recorded, ONLY when the user asks for it in this turn. `do`: 'pause', 'resume', 'mute_coach' (the spoken coach stops talking for \
            this workout), 'unmute_coach', 'add_alert' (with `alert`, the user's own words: 'keep my heart rate under 150', 'tell me when I hit 5 miles', 'warn me above 250 watts', \
            'tell me at 45 minutes'), 'clear_alerts'. 'mute_coach', 'add_alert' and 'clear_alerts' change nothing on the first call and return status=confirmation_required with an \
            ask_user question: ask it and end your reply; call again with the same arguments only if their next message is a plain yes. Returns what was done; tell the user in a few \
            words. Starting, stopping or discarding a workout is the user's own tap: never claim to have done it.
            """,
            parameters: [
                ActionParam("do", "'pause', 'resume', 'mute_coach', 'unmute_coach', 'add_alert' or 'clear_alerts'"),
                ActionParam("alert", "For add_alert: the user's words for the alert", required: false)
            ],
            writes: Self.workoutControlWrites
        ) { args in workoutControl(args) }
    }

    @MainActor
    private func workoutControl(_ args: [String: String]) -> FactValue {
        guard let recorder = services.recorderBox.recorder, case .recording = recorder.lifecycle.phase else {
            return .missing(reason: .notRecorded, detail: "no workout is being recorded")
        }
        switch args["do"]?.lowercased() {
        case "pause": return Self.pause(recorder)
        case "resume": return Self.resume(recorder)
        case "mute_coach": return muteCoach(recorder)
        case "unmute_coach": return Self.mute(recorder, false)
        case "add_alert": return addAlert(args["alert"], to: recorder, confirming: confirmations)
        case "clear_alerts": return clearAlerts(recorder)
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

    private var confirmations: AssistantMemoryNamespace.DestructiveActionContext { .live(services) }

    /// The longest alert wording the coach acts on; it is shown whole in the
    /// app's question.
    static let maxAlertLength = 120

    /// Mutes the spoken coach, and with it the spoken alerts, once the user
    /// has confirmed.
    @MainActor
    private func muteCoach(_ recorder: WorkoutRecorder) -> FactValue {
        guard !recorder.voiceCoach.isMuted else { return ConfirmationAudit.unchanged("the spoken coach was already muted") }
        let question = String(localized: "Mute the spoken coach for the rest of this workout? Your alerts won't be spoken either.", bundle: LanguageManager.appBundle)
        if let ask = confirmations.gate(action: "workout.control.mute_coach", target: Self.workoutTarget(recorder), question: question) { return ask }
        return Self.mute(recorder, true)
    }

    @MainActor
    private static func mute(_ recorder: WorkoutRecorder, _ muted: Bool) -> FactValue {
        recorder.voiceCoach.isMuted = muted
        return .record(["done": .string(muted ? "muted the spoken coach for this workout" : "the spoken coach is talking again")])
    }

    /// What a yes to muting the coach or adding an alert is bound to: the
    /// workout recording when the app asked, by when it started. A yes never
    /// changes a workout started after the question.
    @MainActor
    private static func workoutTarget(_ recorder: WorkoutRecorder) -> String {
        "workout started \(recorder.lifecycle.sessionStartDate?.timeIntervalSince1970 ?? 0)"
    }

    /// What a yes to clearing the alerts is bound to: the `workout` and the
    /// exact alerts it holds. A yes never clears an alert added or swapped
    /// after the question, even when the count the question names is the
    /// same.
    static func clearAlertsTarget(workout: String, alerts: [WorkoutThreshold]) -> String {
        ([workout] + alerts.map(\.id.uuidString).sorted()).joined(separator: " ")
    }

    /// Removes every alert of this workout once the user has confirmed.
    @MainActor
    private func clearAlerts(_ recorder: WorkoutRecorder) -> FactValue {
        let count = recorder.coaching.thresholds.thresholds.count
        guard count > 0 else { return ConfirmationAudit.unchanged("this workout has no alerts") }
        let question = String(localized: "Clear all \(count) alerts for this workout? You won't be warned when you cross them.", bundle: LanguageManager.appBundle)
        let target = Self.clearAlertsTarget(workout: Self.workoutTarget(recorder), alerts: recorder.coaching.thresholds.thresholds)
        if let ask = confirmations.gate(action: "workout.control.clear_alerts", target: target, question: question) { return ask }
        recorder.coaching.thresholds = WorkoutThresholdWatch()
        return .record(["done": .string("cleared every alert for this workout"), "cleared": .integer(count)])
    }

    /// The `alert` argument as the parse, the question and the spoken cue all
    /// read it: cleaned once (`FactTextArgument.singleLine`), so a direction
    /// override cannot make the question show "150" while the alert holds 51.
    static func alertText(_ raw: String?) -> String {
        FactTextArgument.singleLine(raw)
    }

    /// The question the app asks before adding the alert `text`.
    static func addAlertQuestion(_ text: String) -> String {
        String(localized: "Add the alert “\(text)” to this workout?", bundle: LanguageManager.appBundle)
    }

    /// The alert the user said, read by the pre-workout alert parser and
    /// added beside the workout's other alerts once the user has confirmed.
    @MainActor
    private func addAlert(
        _ raw: String?, to recorder: WorkoutRecorder, confirming confirmations: AssistantMemoryNamespace.DestructiveActionContext
    ) -> FactValue {
        let text = Self.alertText(raw)
        guard !text.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "add_alert needs `alert`, the user's words for it")
        }
        guard text.count <= Self.maxAlertLength else {
            return .missing(reason: .invalidParameter, detail: "the alert is \(text.count) characters; keep it to \(Self.maxAlertLength) or fewer")
        }
        guard let alert = WorkoutThreshold.parsePlainText(text) else {
            return .missing(reason: .invalidParameter, detail: "couldn't read '\(text)' as an alert; it understands heart rate, power, elevation, grade, time and distance, e.g. 'keep my heart rate under 150'")
        }
        let target = "\(Self.workoutTarget(recorder)) \(text)"
        if let ask = confirmations.gate(action: "workout.control.add_alert", target: target, question: Self.addAlertQuestion(text)) { return ask }
        recorder.coaching.thresholds.add(alert)
        return .record([
            "done": .string("added the alert"), "alert": .string(text), "metric": .string(alert.metric.rawValue),
            "condition": .string(alert.condition == .greaterThan ? "above" : "below"), "value": .double(alert.value)
        ])
    }

    /// An alert the user asked for out loud and the app read itself
    /// (`SpokenRequest`): the same question, yes and alert as `add_alert`.
    /// Nil when there is nothing to add it to.
    @MainActor
    func addSpokenAlert(_ words: String, confirming context: AssistantMemoryNamespace.DestructiveActionContext) -> SpokenRequestOutcome? {
        guard let recorder = services.recorderBox.recorder, case .recording = recorder.lifecycle.phase,
              case let .record(result) = addAlert(words, to: recorder, confirming: context) else { return nil }
        return result["done"] == nil ? .awaitingSpokenYes : .spokenChangeMade
    }
}
