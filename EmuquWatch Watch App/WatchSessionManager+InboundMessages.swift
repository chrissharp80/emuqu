// Applying a message from the iPhone: the decoded snapshot's fields, the
// recording and pause state, and the commands it carries.

import Foundation
import os
import WatchKit

extension WatchSessionManager {
    /// Everything one inbound WCSession message carries, already decoded.
    ///
    /// The three delegate callbacks must not hand the raw
    /// `[String: Any]` across the `@MainActor` hop, which is an error under
    /// Swift 6: `Any` is not Sendable, so the dictionary could in principle be
    /// mutated behind the hop. Decoding happens in the callback and only
    /// this value crosses. `WatchMessageDecoding` is pure and typed.
    struct InboundMessage: Sendable {
        let update: WatchMessageDecoding.StateUpdate
        let command: WatchMessageDecoding.Command?
        /// Captured before the hop so the DEBUG log keeps its schema line
        /// without carrying the untyped dictionary along with it.
        let keys: [String]

        nonisolated init(_ message: [String: Any]) {
            update = WatchMessageDecoding.decode(message)
            command = WatchMessageDecoding.command(message)
            keys = message.keys.sorted()
        }
    }

    /// "Connected to iPhone" only while the phone is reachable: a queued
    /// context or user-info delivery also lands here when it is not.
    func apply(_ message: InboundMessage) {
        defer { onPhoneMessageApplied?(isRecording) }
        messagesReceived += 1
        logReceipt(message)
        // A message sent before the newest one applied is dropped whole: its
        // numbers, pause state and commands are as stale as its recording
        // flag, and a late stop from the last workout ended this one's
        // keep-alive session.
        guard isCurrent(message.update) else { return }
        if WatchMessageDecoding.recordingTransition(wasRecording: isRecording, update: message.update) == .started {
            resetWorkoutMetrics()
        }
        applyDisplayFields(message.update)
        applyRecording(message.update)
        applyVoiceChatState(message.update)
        if isReachable, Date() >= statusHeldUntil {
            statusLine = String(localized: "Connected to iPhone")
        }

        guard let command = message.command else { return }
        applyCommand(command)
    }

    /// Logging at info in every build would expose the WCSession message
    /// schema (heartRate, alpha1, band, sport, …) to anyone with sysdiagnose
    /// access. Schema is benign; pattern-of-use isn't. Debug-only.
    private func logReceipt(_ message: InboundMessage) {
        #if DEBUG
        if messagesReceived <= 3 || messagesReceived % 10 == 0 {
            log.info("[WatchSession] received message #\(self.messagesReceived), keys=\(message.keys.joined(separator: ","))")
        }
        #endif
    }

    /// The pure display fields: absent means unchanged, in every case.
    ///
    /// The three groups below are the three kinds of thing this
    /// message carries: values to show, a recording state machine, and a
    /// command verb. None of the assignments here reads another's result.
    private func applyDisplayFields(_ update: WatchMessageDecoding.StateUpdate) {
        applyWorkoutMetrics(update)
        applyModeAndPauseState(update)
    }

    /// What the live screen shows: the numbers coming off the current session.
    private func applyWorkoutMetrics(_ update: WatchMessageDecoding.StateUpdate) {
        applyOptionalMetrics(update)
        if let peak = update.peakHR { peakHR = peak }
        if let elapsed = update.elapsedSeconds { elapsedSeconds = elapsed }
        if let dist = update.distanceMeters { distanceMeters = dist }
        if let b = update.band { band = b }
        if let gain = update.elevationGainMeters { elevationGainMeters = gain }
    }

    /// The metrics iOS leaves out of a tick when it has no value. On a
    /// `liveState` tick, absent means "not measured" and clears the value, so
    /// a dropped strap shows "—" rather than its last heart rate as live;
    /// any other message leaves them alone.
    private func applyOptionalMetrics(_ update: WatchMessageDecoding.StateUpdate) {
        if update.isLiveSnapshot {
            heartRate = update.heartRate
            hrPercentOfMax = update.hrPercentOfMax
            paceDisplay = update.paceDisplay
            alpha1 = update.alpha1
            cadenceSpm = update.cadenceSpm
            targetZone = update.targetZone
            return
        }
        if let hr = update.heartRate { heartRate = hr }
        if let pct = update.hrPercentOfMax { hrPercentOfMax = pct }
        if let pace = update.paceDisplay { paceDisplay = pace }
        if let a = update.alpha1 { alpha1 = a }
        if let cad = update.cadenceSpm { cadenceSpm = cad }
        if let zone = update.targetZone { targetZone = zone }
    }

    /// A new workout starts from blank, not from the last one's numbers.
    private func resetWorkoutMetrics() {
        heartRate = nil
        hrPercentOfMax = nil
        peakHR = 0
        elapsedSeconds = 0
        distanceMeters = 0
        paceDisplay = nil
        alpha1 = nil
        band = "—"
        cadenceSpm = nil
        elevationGainMeters = 0
        targetZone = nil
        workoutNotSaved = false
    }

    /// How the screen should be configured, rather than what it shows.
    private func applyModeAndPauseState(_ update: WatchMessageDecoding.StateUpdate) {
        if let sport = update.sportLabel { sportLabel = sport }
        if let raw = update.sportRaw { sportRaw = raw }
        if let units = update.unitsPreference { unitsPreference = units }
        // Watch behavior mode (display-only vs legacy).
        // Stays sticky: once iOS has told us, we keep that value
        // until a new push overrides it.
        if let mode = update.displayOnlyMode { displayOnlyMode = mode }
        if let paused = update.isPaused { isPaused = paused }
        if let auto = update.autoPaused { autoPaused = auto }
    }

    /// The true → false transition is what shows the Save & Done screen, with
    /// no separate "workoutFinished" message. A Watch launch that starts out
    /// not recording does not trigger it.
    /// `apply` drops a message older than the newest already applied.
    /// The iPhone sends on three channels that arrive in no set order, and
    /// its last live tick lingers in the application context; landing after
    /// the stop, that tick put the Watch back to "Recording" and restarted
    /// its workout session with the phone app gone.
    private func applyRecording(_ update: WatchMessageDecoding.StateUpdate) {
        guard let rec = update.isRecording else { return }
        let wasRecording = isRecording
        justCompleted = WatchMessageDecoding.justCompleted(
            current: justCompleted, wasRecording: wasRecording, update: update
        )
        if WatchMessageDecoding.clearsStartWorkoutRequest(update: update) { clearStartWorkoutRequest() }
        isRecording = rec
        driveKeepAliveSession(wasRecording: wasRecording, update: update)
    }

    /// True unless the update was sent before the newest one applied
    /// (`WatchMessageDecoding.isCurrent`, which also lets go of a newest send
    /// time left ahead by an iPhone clock that stepped back); records its send
    /// time when it is applied.
    private func isCurrent(_ update: WatchMessageDecoding.StateUpdate) -> Bool {
        guard let sentAt = update.sentAt else { return true }
        let now = Date().timeIntervalSince1970
        guard WatchMessageDecoding.isCurrent(sentAt: sentAt, newestApplied: lastRecordingStateSentAt, now: now) else {
            return false
        }
        lastRecordingStateSentAt = sentAt
        return true
    }

    /// The Watch must own a running `HKWorkoutSession` for the whole workout,
    /// or watchOS suspends — and may terminate — the app the moment the screen
    /// darkens, dropping the session and offering a NEW workout on reopen.
    ///
    /// Driven off `isRecording` rather than the mode-gated `startWorkout`
    /// message, so it re-arms after a relaunch mid-workout: the
    /// `requestCurrentState` reply carries `isRecording: true` and lands here. The session is discarded on stop and
    /// never finalized into a saved workout, so it cannot duplicate the
    /// iPhone's. Runs in both display-only and legacy modes.
    ///
    /// The iPhone reporting it is not recording, with no transition, lets go
    /// of a session watchOS handed back after a relaunch that the iPhone never
    /// asked for (`WatchWorkoutManager.notePhoneNotRecording`).
    private func driveKeepAliveSession(wasRecording: Bool, update: WatchMessageDecoding.StateUpdate) {
        switch WatchMessageDecoding.recordingTransition(wasRecording: wasRecording, update: update) {
        case .started: workoutManager?.start(sportRaw: sportRaw)
        case .stopped: workoutManager?.stop()
        case .none: if update.isRecording == false { workoutManager?.notePhoneNotRecording(sentAt: update.sentAt) }
        }
    }

    private func applyCommand(_ command: WatchMessageDecoding.Command) {
        switch command {
        case .startWorkout: startWorkoutIfAllowed(command)
        case .stopWorkout: workoutManager?.stop()
        case let .strapState(connected, deviceName): applyStrapState(connected, name: deviceName)
        case .liveState, .voiceChatState: break
        case let .coachAlert(urgent, firedAt): playCoachAlert(urgent: urgent, firedAt: firedAt)
        case let .workoutSaveState(notSaved): workoutNotSaved = notSaved
        case let .unknown(raw): noteUnrecognisedCommand(raw)
        }
    }

    /// The wrist haptic for a coach alert the iPhone fired (a strap drop, a
    /// user-set threshold, a heart-rate spike or cadence drop): `.failure`
    /// for an urgent one, `.notification` otherwise. One that arrives too
    /// late to mean anything (`WatchMessageDecoding.playsCoachAlert`) plays
    /// nothing. The iPhone decides whether alerts are on; the Watch only
    /// plays what it is sent.
    private func playCoachAlert(urgent: Bool, firedAt: Double?) {
        guard WatchMessageDecoding.playsCoachAlert(firedAt: firedAt, now: Date().timeIntervalSince1970) else { return }
        WKInterfaceDevice.current().play(urgent ? .failure : .notification)
    }

    /// The `startWorkout` command starts the keep-alive session only in legacy
    /// mode. In display-only mode iOS does not send it, and the session follows
    /// `isRecording` alone (`driveKeepAliveSession`, which starts it for every
    /// recording workout in both modes); a stray command there is refused so it
    /// cannot start a session while the iPhone is not recording.
    private func startWorkoutIfAllowed(_ command: WatchMessageDecoding.Command) {
        guard WatchMessageDecoding.shouldStartWorkout(for: command, displayOnlyMode: displayOnlyMode) else {
            return
        }
        workoutManager?.start(sportRaw: sportRaw)
    }

    /// In display-only mode this is the Watch's ONLY signal for whether the
    /// strap is paired and reachable, pushed by iOS on connect, disconnect and
    /// battery change. In legacy mode the Watch's own connector stays canonical
    /// for HR — because the Polar SDK's disconnect callback fires 30–60 s late
    /// — and this only tints the pre-workout button.
    private func applyStrapState(_ connected: Bool?, name: String?) {
        if let connected { phoneStrapConnected = connected }
        phoneStrapDeviceName = name
    }

    /// Carried, not silently dropped: a verb this build does not recognise
    /// means a newer iOS build is talking to an older Watch build, and which
    /// verb it was is the whole diagnostic.
    private func noteUnrecognisedCommand(_ raw: String) {
        #if DEBUG
            log.info("[WatchSession] unrecognised message type=\(raw)")
        #else
            _ = raw
        #endif
    }
}
