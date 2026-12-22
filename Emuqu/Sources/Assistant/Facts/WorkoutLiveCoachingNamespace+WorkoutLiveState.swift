// workout.live thresholds, interval progress and the post-Stop HRR capture
// state, read from the running workout.

import CoreLocation
import Foundation

extension WorkoutLiveCoachingNamespace {
    // ── Thresholds (user-declared physiological constraints) ──
    var workoutLiveThresholdsActiveEntry: FactEntry {
        .fixed(
            key: "workout.live.thresholds.active",
            description: "List of physiological thresholds the user pre-set for THIS workout (e.g. 'HR > 135 for 30s', 'stay above zone 2 power'). Empty when the user chose silent mode. Returned only while a workout is recording.",
            valueType: "List"
        ) { self.resolveActiveThresholds() }
    }

    private func resolveActiveThresholds() -> FactValue {
        guard let s = self.snapshot() else {
            return .missing(reason: .notRecorded, detail: "no workout active")
        }
        // An empty list (no thresholds set, or silent mode) is the answer,
        // not missing data.
        return .list(s.activeThresholds.map { activeThresholdRecord($0) })
    }

    private func activeThresholdRecord(_ t: AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot) -> FactValue {
        .record([
            "id": .string(t.id),
            "metric": .string(t.metric),
            "condition": .string(t.condition),
            "value": .double(t.value),
            "debounce_sec": .integer(t.debounceSec),
            "cooldown_sec": .integer(t.cooldownSec),
            "user_cue": .from(t.userCue)
        ])
    }

    var workoutLiveThresholdsAnyBreachingEntry: FactEntry {
        .fixed(
            key: "workout.live.thresholds.any_breaching",
            description: "Whether any user-declared threshold is currently breached past its debounce. Cheap; useful as a guard before fetching the per-threshold breach detail.",
            valueType: "Bool"
        ) {
            guard let s = self.snapshot() else {
                return .missing(reason: .notRecorded, detail: "no workout active")
            }
            let breaching = s.activeThresholds.contains { t in
                Self.isPastDebounce(secs: s.thresholdBreachSec[t.id] ?? 0, debounceSec: t.debounceSec)
            }
            guard breaching || s.thresholdBreachWithheld.isEmpty else { return Self.breachCountWithheld }
            return .boolean(breaching)
        }
    }

    /// The answer in place of a breach count this provider is not given
    /// (`LiveWorkoutSnapshot.thresholdBreachWithheld`).
    private static var breachCountWithheld: FactValue {
        AppleHealthWithheld.answer("How long a threshold's reading has been past its line")
    }

    var workoutLiveThresholdsBreachStateEntry: FactEntry {
        .fixed(
            key: "workout.live.thresholds.breach_state",
            description: "Per-threshold breach progress: for each active threshold, how many CONSECUTIVE seconds the metric has been outside the band. 0 means safely inside. When the value crosses the threshold's debounce_sec the coach fires.",
            valueType: "List"
        ) { self.resolveThresholdBreachState() }
    }

    private func resolveThresholdBreachState() -> FactValue {
        guard let s = self.snapshot() else {
            return .missing(reason: .notRecorded, detail: "no workout active")
        }
        if s.activeThresholds.isEmpty {
            return .missing(reason: .notRecorded, detail: "no thresholds set for this workout")
        }
        return .list(s.activeThresholds.map { t in
            s.thresholdBreachWithheld.contains(t.id)
                ? withheldBreachStateRecord(t) : breachStateRecord(t, secs: s.thresholdBreachSec[t.id] ?? 0)
        })
    }

    private func withheldBreachStateRecord(_ t: AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot) -> FactValue {
        .record([
            "id": .string(t.id),
            "metric": .string(t.metric),
            "breach_seconds": Self.breachCountWithheld,
            "debounce_seconds": .integer(t.debounceSec)
        ])
    }

    private func breachStateRecord(_ t: AssistantContext.LiveWorkoutSnapshot.ThresholdSnapshot, secs: Int) -> FactValue {
        .record([
            "id": .string(t.id),
            "metric": .string(t.metric),
            "breach_seconds": .integer(secs),
            "debounce_seconds": .integer(t.debounceSec),
            "is_breaching_past_debounce": .boolean(Self.isPastDebounce(secs: secs, debounceSec: t.debounceSec))
        ])
    }

    /// A threshold is breaching only once it has actually been outside its
    /// band. `secs > 0` matters for milestones, built with a 0 s debounce:
    /// without it, 0 >= 0 marks "tell me at 5 km" as breached from the start.
    private static func isPastDebounce(secs: Int, debounceSec: Int) -> Bool {
        secs > 0 && secs >= debounceSec
    }

    // ── Interval plan progress ────────────────────────────────
    var workoutLiveIntervalActiveEntry: FactEntry {
        .fixed(
            key: "workout.live.interval.active",
            description: "Whether a structured interval plan is currently bound to this workout. False when the user chose free-form, or when the plan finished.",
            valueType: "Bool"
        ) {
            guard let s = self.snapshot() else {
                return .missing(reason: .notRecorded, detail: "no workout active")
            }
            return .boolean(s.intervalProgress != nil)
        }
    }

    var workoutLiveIntervalCurrentStepEntry: FactEntry {
        .fixed(
            key: "workout.live.interval.current_step",
            description: """
            Current interval step, with label, 1-based step number, total steps, elapsed seconds in this step, seconds remaining (timed step) or step_distance_remaining_m \
            (distance step), and the target: target_kind with target_zone, target_low_bpm/target_high_bpm, target_pace_sec_per_km or target_effort.
            """,
            valueType: "Record"
        ) {
            self.intervalCurrentStepRecord()
        }
    }

    private func intervalCurrentStepRecord() -> FactValue {
        guard let s = self.snapshot() else { return .missing(reason: .notRecorded, detail: "no workout active") }
        return WorkoutLiveNamespace.intervalStepFields(s)["interval_step"] ?? .missing(reason: .notRecorded, detail: "no interval plan bound")
    }

    var workoutLiveIntervalNextStepEntry: FactEntry {
        .fixed(
            key: "workout.live.interval.next_step",
            description: "Label for the step that comes after the current one. Null when this is the final step.",
            valueType: "String"
        ) {
            guard let s = self.snapshot() else {
                return .missing(reason: .notRecorded, detail: "no workout active")
            }
            guard let p = s.intervalProgress else {
                return .missing(reason: .notRecorded, detail: "no interval plan bound")
            }
            return .from(p.nextStepLabel, detail: "this is the final step")
        }
    }

    // ── HRR capture state (post-stop window) ──────────────────
    var workoutLiveHrrCaptureStatusEntry: FactEntry {
        .fixed(
            key: "workout.live.hrr_capture_status",
            description: """
            Coarse state of the post-Stop heart-rate-recovery capture window (which can run for up to 120 s after the user taps Stop). Values: 'capturing_or_active' (a workout is running or its post-Stop window is still open — \
            the drops may not be written yet) or 'idle' (no workout and no open window). It cannot tell whether the drops were saved; for the recorded HRR, read the finished workout. Use this when the user asks 'how's my HRR?' \
            immediately after stopping.
            """,
            valueType: "String"
        ) {
            // The live-workout broker has a snapshot while a workout runs;
            // the recorder holds each post-Stop capture's state.
            let open = services.liveWorkoutFeed.isRecording || postStopHRRWindowOpen()
            return .string(open ? "capturing_or_active" : "idle")
        }
    }

    /// True while a post-Stop heart-rate-recovery capture is running in this
    /// process (`WorkoutLifecycle.hrrCaptures`). The broker is cleared at
    /// Stop, before the capture starts, so it cannot show this window.
    @MainActor private func postStopHRRWindowOpen() -> Bool {
        services.recorderBox.recorder?.lifecycle.isCapturingHRR ?? false
    }
}
