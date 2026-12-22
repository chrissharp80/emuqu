import AVFoundation
import Combine
import CoreLocation
import Foundation

// MARK: - Workout Voice Coach
//
// Sits above the trigger engine and owns the output side: a fired `.spoken`
// event, a mile marker or a route line goes to the voice conversation, which
// speaks it over AirPods; a `.haptic` or urgent event is felt as a phone and
// a Watch haptic (an urgent `.haptic` one is spoken too); `.silent` events
// stay quiet. Also tracks the in-session mute.
//
// The coach is observer-shaped: it's handed a WorkoutAIContext snapshot from
// the recorder's tick loop and decides what (if anything) to do with it.
// Silence is the default; the rule engine has to earn an interruption.
@Observable
@MainActor
final class WorkoutVoiceCoach {
    // MARK: Published

    /// Global mute — toggle from the recording UI to silence all coach output.
    /// Muting also drops the scripted lines already waiting in the
    /// conversation's trigger queue, so nothing handed over before the tap
    /// plays after it.
    var isMuted = false {
        didSet {
            guard isMuted, !oldValue else { return }
            conversation?.discardPendingSpokenTriggers()
        }
    }

    /// The last `limit` cues the coach fired this workout, oldest first,
    /// each marked whether a provider that may train on its input may be
    /// shown it (`WorkoutTriggerEngine.Event.sharedWithoutAppleHealth`).
    func recentCoachCues(limit: Int = 5) -> [LiveCoachCue] {
        engine.history.suffix(limit).map {
            .init(said: $0.message, ruleID: $0.ruleID, saidAt: $0.firedAt, sharedWithoutAppleHealth: $0.sharedWithoutAppleHealth)
        }
    }

    // MARK: Dependencies

    private let engine: WorkoutTriggerEngine
    private weak var watchBridge: WatchConnectivityBridge?
    /// Every line the coach says goes through the conversation's
    /// `handleTrigger`, which queues it behind the user's words and the AI's
    /// reply or plays it now. Set by `WorkoutRecorder` to the app's one
    /// conversation, which outlives the coach; while it is unset, nothing is
    /// said.
    weak var conversation: VoiceConversationController?

    /// Has this session played the
    /// "Coach here." identification preamble yet? First spoken
    /// line of each workout gets the announcement so the user knows
    /// which AI mouth is talking; subsequent lines drop the preamble
    /// to avoid being chatty. Reset on `reset()` (new session start).
    private var hasAnnouncedSubsystem = false

    /// Per-workout state for the mile-marker
    /// notifications tier (`WorkoutMileMarkerEngine`). Holds the
    /// last-fired marker index plus the start-of-split snapshots
    /// used to compute split deltas. Reset to a fresh value at
    /// workout start via `reset()`.
    private var mileMarkerState = MileMarkerState()

    /// Per-workout state for the turn-by-turn alert
    /// engine. Tracks which step + threshold (far / near / at-turn)
    /// has already been announced so each fires exactly once per
    /// step. Reset on `reset()` (new workout).
    private var turnAlertState = TurnAlertState()

    /// Per-workout state for the post-turn split
    /// engine. Tracks leg start metrics (distance / time / HR sum)
    /// so a "you turned, last leg was X" line can be built when
    /// the route advances. Reset on `reset()`.
    private var turnMarkerState = TurnMarkerState()

    /// When the route the engines are tracking was engaged. A different
    /// value means a new route, which resets both route-engine states.
    private var routeEngagedAt: Date?

    /// Plays one alert haptic; `true` for an urgent alert. Defaults to the
    /// phone's haptic (`HapticCuePlayer.Cue.coachAlert`, a vibration when
    /// the app is in the background) plus a wrist haptic sent to the Watch.
    private let playAlertHaptic: @MainActor (_ urgent: Bool) -> Void

    /// The user's settings, read on every tick.
    private let settingsProvider: @MainActor () -> UserSettings
    /// The route the turn engines follow.
    private let activeRoute: ActiveRouteSession
    /// The fallback position when the workout has no GPS fix of its own.
    private let ambientLocation: AmbientLocationService

    /// `engine` left out is one over the default rules, reading
    /// `settingsProvider`. `haptics` plays the phone side of an alert unless
    /// `alertHaptic` replaces the whole alert haptic.
    init(
        settingsProvider: @escaping @MainActor () -> UserSettings,
        activeRoute: ActiveRouteSession,
        ambientLocation: AmbientLocationService,
        haptics: HapticCuePlayer,
        engine: WorkoutTriggerEngine? = nil,
        watchBridge: WatchConnectivityBridge? = nil,
        alertHaptic: (@MainActor (_ urgent: Bool) -> Void)? = nil
    ) {
        self.settingsProvider = settingsProvider
        self.activeRoute = activeRoute
        self.ambientLocation = ambientLocation
        self.engine = engine ?? WorkoutTriggerEngine(settingsProvider: settingsProvider)
        self.watchBridge = watchBridge
        self.playAlertHaptic = alertHaptic ?? { [weak watchBridge] urgent in
            haptics.play(.coachAlert(urgent: urgent))
            watchBridge?.sendCoachAlertHaptic(urgent: urgent)
        }
    }

    // MARK: - Evaluate

    /// Push a context snapshot through the engine and handle any events.
    /// `withheld` names the readings a provider that may train on its input
    /// is not given now, read only when a rule fires, so each cue is marked
    /// with whether such a provider may be shown it.
    ///
    /// Alerts, spoken and haptic, are gated on BOTH the in-session `isMuted`
    /// toggle AND the persistent `coachAlertsEnabled` setting. The engines
    /// evaluate either way, so their per-workout state keeps moving while
    /// muted: unmuting at mile 4.2 doesn't announce a "split" that covers the
    /// two miles run in silence. A `.spoken` or `.haptic` rule's own cooldown
    /// is the exception: the trigger engine doesn't fire it while it can't
    /// be delivered (`canAlert`), so a threshold still breached at unmute
    /// speaks.
    ///
    /// Tier 2 mile-marker notifications run independently of alerts —
    /// they have their own toggle (`enableMileMarkerNotifications`,
    /// off by default) and don't write to alert history. The mile-marker
    /// engine runs with the toggle off too, so switching it on mid-workout
    /// announces the next marker with its own split rather than one
    /// spanning the workout so far. Both share the in-session `isMuted`
    /// button (one place to silence everything in flight). Routine
    /// trigger-engine lines are not spoken while an AI conversation turn is
    /// in flight (`dispatch`; their haptic still plays); everything else
    /// that is said goes through
    /// `conversation.handleTrigger`, which queues a routine line while the
    /// user is mid-utterance or the AI is busy, and plays an urgent one now.
    ///
    /// Turn-by-turn alerts and turn-marker splits
    /// BOTH require an active route from `directions.routeTo`.
    /// `tickRouteEngines` resolves the step result ONCE and hands it to
    /// whichever engines the user has opted into. When no route is
    /// engaged, both engines no-op — cheaper than letting them
    /// walk through their state machines.
    func tick(context: WorkoutAIContext, withheld: () -> Set<LiveReading>) {
        let settings = settingsProvider()
        let canAlert = settings.coachAlertsEnabled && !isMuted
        let events = engine.evaluate(context: context, canAlert: canAlert, withheld: withheld)
        if canAlert {
            for event in events {
                dispatch(event: event)
            }
        }
        tickMileMarker(context: context, settings: settings)
        if settings.enableTurnByTurnAlerts || settings.enableTurnMarkerUpdates {
            tickRouteEngines(context: context, settings: settings)
        }
    }

    /// Run the mile-marker engine every tick, so its marker count and split
    /// start stay current, and hand a payload to the conversation's trigger
    /// queue only while the notifications are on and the coach is unmuted.
    private func tickMileMarker(context: WorkoutAIContext, settings: UserSettings) {
        let imperial = UnitsPreferenceStore.current.resolved == .imperial
        let result = WorkoutMileMarkerEngine.evaluate(
            context: context,
            state: mileMarkerState,
            interval: settings.mileMarkerInterval,
            unitsImperial: imperial
        )
        mileMarkerState = result.nextState
        guard settings.enableMileMarkerNotifications, !isMuted, let payload = result.payload,
              let conversation else { return }
        conversation.handleTrigger(message: MileMarkerFormatter.render(payload: payload, unitsImperial: imperial))
    }

    /// Run the turn-by-turn alert + post-turn marker engines for
    /// the active route. Both consult `ActiveRouteSession` for the
    /// step-result snapshot; if no route is engaged this exits
    /// fast. Each engine's payload (when one fires) routes through
    /// the same in-conversation-aware trigger queue as mile
    /// markers — guarantees we never wipe an in-flight user
    /// utterance.
    ///
    /// `snapshot()` and `currentStep(for:)` each take the session's lock on
    /// their own, so a route engaged between the two would pair one route's
    /// step count with the other's step. The snapshot is read again after
    /// the step; a different `engagedAt` skips this tick, and the next one
    /// reads the new route throughout.
    private func tickRouteEngines(context: WorkoutAIContext, settings: UserSettings) {
        let route = activeRoute
        guard let snapshot = route.snapshot(), let fix = routeFix(context: context),
              let stepResult = route.currentStep(for: fix),
              route.snapshot()?.engagedAt == snapshot.engagedAt
        else { return }
        resetRouteStateIfNewRoute(engagedAt: snapshot.engagedAt)
        let imperial = UnitsPreferenceStore.current.resolved == .imperial
        if settings.enableTurnByTurnAlerts {
            tickTurnAlert(step: stepResult, stepCount: snapshot.stepCount, imperial: imperial)
        }
        if settings.enableTurnMarkerUpdates {
            let marker = TurnMarkerEngine.evaluate(step: stepResult, context: context, state: turnMarkerState)
            turnMarkerState = marker.nextState
            if let payload = marker.payload {
                announceRouteLine(TurnMarkerFormatter.render(payload: payload, unitsImperial: imperial))
            }
        }
    }

    /// Run the turn-alert engine for one step result and speak its payload.
    private func tickTurnAlert(step: ActiveRouteSession.StepResult, stepCount: Int, imperial: Bool) {
        let isFinalStep = step.currentStepIndex >= stepCount - 1
        let alert = TurnAlertEngine.evaluate(step: step, state: turnAlertState, isFinalStep: isFinalStep)
        turnAlertState = alert.nextState
        if let payload = alert.payload {
            announceRouteLine(TurnAlertFormatter.render(payload: payload, unitsImperial: imperial))
        }
    }

    /// The position to measure turn distances from: the workout's own GPS
    /// fix from this tick's snapshot (best-accuracy, unfiltered updates),
    /// else a fix from `AmbientLocationService` no older than
    /// `ambientFixMaxAgeSec`. The ambient service runs at 100 m accuracy
    /// with a 50 m distance filter, too coarse to land inside the turn
    /// thresholds on its own.
    private func routeFix(context: WorkoutAIContext) -> CLLocation? {
        if let lat = context.currentLatitude, let lon = context.currentLongitude {
            return CLLocation(latitude: lat, longitude: lon)
        }
        return ambientLocation.cachedLocation(maxAgeSec: Self.ambientFixMaxAgeSec)
    }

    /// Oldest ambient fix the route engines accept when the workout has no
    /// GPS fix of its own.
    private static let ambientFixMaxAgeSec: TimeInterval = 10

    /// A route engaged mid-workout (the AI loading a second route) starts
    /// both route engines afresh, so the arrival flag and leg baseline of
    /// the previous route don't carry over to step indices of the new one.
    private func resetRouteStateIfNewRoute(engagedAt: Date) {
        guard engagedAt != routeEngagedAt else { return }
        routeEngagedAt = engagedAt
        turnAlertState = TurnAlertState()
        turnMarkerState = TurnMarkerState()
    }

    /// Hand one route line to the conversation's trigger queue, so it
    /// respects the in-progress-user-utterance guard. Marked a route line:
    /// queued behind a reply, a newer one replaces it and it expires, so a
    /// turn alert never plays after the turn has passed. An empty body is a
    /// no-op — the formatters return "" when a payload has nothing worth
    /// saying.
    private func announceRouteLine(_ body: String) {
        guard !isMuted, !body.isEmpty, let conversation else { return }
        conversation.handleTrigger(message: body, isRouteLine: true)
    }

    /// Reset cooldowns and the event log — called when a new session starts.
    /// Touches no audio: the conversation speaks every line.
    func reset() {
        engine.reset()
        // Re-arm the subsystem-identification preamble for the new session.
        hasAnnouncedSubsystem = false
        // Fresh mile-marker state so split 1 of every
        // workout fires cleanly without inheriting last session's
        // marker counter.
        mileMarkerState = MileMarkerState()
        // Fresh turn-engine state so the first alert
        // / post-turn split of each workout don't inherit prior
        // session's threshold counter or leg-start metrics.
        turnAlertState = TurnAlertState()
        turnMarkerState = TurnMarkerState()
        routeEngagedAt = nil
    }

    // MARK: - Dispatch

    /// Delivers one fired event. A `.haptic` or urgent event plays the alert
    /// haptic on the phone and the Watch. A `.spoken` event, and an urgent
    /// `.haptic` one (the strap drop), is then spoken with the rule's
    /// message. `.silent` events are only kept in the engine's history.
    ///
    /// When the user is mid-AI-voice-conversation, a routine line is not
    /// spoken, so the coach doesn't cut the AI's reply; its haptic, which
    /// interrupts no audio, still plays. Urgent lines (strap dropped,
    /// user-declared threshold breach) are spoken anyway — the user opted
    /// into those alerts explicitly. Suppressed lines still sit in the
    /// engine's in-memory history.
    ///
    /// Called by `tick` only while alerts can be delivered (`canAlert`).
    func dispatch(event: WorkoutTriggerEngine.Event) {
        let urgent = event.urgency == .urgent
        if event.tier == .haptic || urgent { playAlertHaptic(urgent) }
        guard event.tier == .spoken || (event.tier == .haptic && urgent) else { return }
        if !urgent, conversation?.isAIInFlight == true {
            debugLog("[WorkoutVoiceCoach] suppressing routine trigger '\(event.ruleID)' — AI conversation active")
            return
        }
        dispatchSpoken(event)
    }

    /// Prefix automated alerts with "Coach alert —"
    /// so the user can audibly tell a scripted trigger apart
    /// from a conversational AI line. The AI's own
    /// voice never starts with this phrase, so the distinction
    /// is unambiguous in headphones.
    ///
    /// Triggers are secondary: the conversation preempts or queues them
    /// (cancelling TTS / LLM stream cleanly when it preempts).
    ///
    /// The event's urgency passes through. Routine
    /// triggers respect "user is mid-utterance, queue me";
    /// urgent triggers (heart-rate threshold breaches,
    /// strap-drop, future SOS) preempt anyway and the
    /// controller copies the user's in-progress dictation
    /// to the clipboard so they can paste it back.
    private func dispatchSpoken(_ event: WorkoutTriggerEngine.Event) {
        guard let conversation else { return }
        let tagged = announcedAlertText(Self.taggedAlertText(event.message))
        let urgency: VoiceConversationController.TriggerUrgency =
            event.urgency == .urgent ? .urgent : .routine
        conversation.handleTrigger(message: tagged, urgency: urgency)
    }

    /// On the FIRST spoken line of
    /// each session, prepend the subsystem identification
    /// ("Coach here.") so the user knows which AI is
    /// talking before the alert content lands. Subsequent
    /// lines stay terse to avoid being chatty.
    ///
    /// Not only on the first trigger, though: if
    /// "Coach here." is said once per
    /// session, later mid-conversation interruptions
    /// just cut the AI's voice and start the alert
    /// with "Coach alert —", which sounds like one continuous
    /// conversation. When the coach
    /// is about to PREEMPT an in-flight AI conversation, we
    /// re-announce the handoff so the speaker switch is
    /// unambiguous in headphones. When the AI is idle (no
    /// conversation in flight), the prefix alone is enough.
    private func announcedAlertText(_ body: String) -> String {
        let willPreemptConversation = conversation?.isAIInFlight ?? false
        guard !hasAnnouncedSubsystem || willPreemptConversation else { return body }
        hasAnnouncedSubsystem = true
        return AssistantSubsystem.workoutVoiceCoach.voiceAnnouncement + " " + body
    }

    // MARK: - TTS

    /// Prefix trigger-engine alert text with a clear lead-in so the user
    /// can tell an automated alert apart from the conversational AI's
    /// voice. Only alerts carry it: mile-marker and route lines
    /// announce themselves by their shape ("Mile 3 in 8:45", "In 200 feet,
    /// turn right").
    static func taggedAlertText(_ message: String) -> String {
        String(localized: "Coach alert — ", bundle: LanguageManager.appBundle) + message
    }

    /// Scripted cue text is localized through `LanguageManager.appBundle`,
    /// so speak it with the app language's voice rather than the system
    /// locale's — otherwise a German cue could be read by an English voice
    /// (or vice versa). A compact voice, as for the start cue: one that
    /// isn't downloaded yet blocks the first `speak()` while iOS fetches it.
    ///
    /// Safe on the main actor: it only reads the voice cache. On a miss (the
    /// speech service still starting, or the app language just changed) it
    /// returns nil, so the caller's default voice speaks this line, and the
    /// cache is filled off the main actor for the next one.
    static func appLanguageVoice() -> AVSpeechSynthesisVoice? {
        WorkoutStartCue.cachedCompactVoiceIfReady(
            forLanguage: LanguageManager.appLocale.language.languageCode?.identifier ?? "en"
        )
    }
}
