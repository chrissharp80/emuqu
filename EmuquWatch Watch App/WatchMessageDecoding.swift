import Foundation
import HealthKit

/// Pure decoding of the phone → Watch `WCSession` message payload.
///
/// `WatchSessionManager.apply(_:)` has three jobs: read loosely-typed values
/// out of a `[String: Any]`, decide which state transitions those values
/// imply, and perform the side effects those transitions require (starting
/// and stopping `HKWorkoutSession`, cancelling in-flight timeout tasks,
/// updating observed properties).
///
/// The first two are pure and carry all the subtle rules. The third is not
/// testable without a paired Watch and a live `WCSession`. So the first two
/// live here, as value types, and `apply(_:)` is a thin shell that decodes
/// once and then performs whatever the decode says. Welding the decode to the
/// side effects is what makes a Watch target untestable. The rules below are
/// the ones worth pinning:
///
/// - `justCompleted` fires only on a true → false `isRecording` transition, so
///   a cold Watch launch that starts out `false` does not show a "Save & Done"
///   banner for a workout that never happened.
/// - `displayOnlyMode` is **sticky**: absent from a message means "unchanged",
///   not "false". iOS tells the Watch once and the Watch must not forget it
///   when a subsequent partial update arrives.
/// - A `liveState` tick is a whole snapshot. iOS leaves an optional metric
///   out of it when that metric is not measured, so on a tick an absent
///   heart rate, pace, α1, cadence or target zone means "none", not
///   "unchanged".
/// - A `startWorkout` message is refused in display-only mode, where the
///   Watch's workout session follows the iPhone's `isRecording` alone (iOS
///   does not send the message in that mode), so a stray one cannot start a
///   session while the iPhone is not recording.
///
/// ## Isolation
///
/// Explicitly `nonisolated`. The Watch target builds with
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, which would otherwise put these
/// static methods on the main actor — and they would then be unusable from the
/// `WCSession` delegate callbacks that are their only real caller, which arrive
/// off the main actor. Nothing here touches shared state, so main-actor
/// isolation would buy nothing and cost a hop (or a warning).
nonisolated enum WatchMessageDecoding {}

// MARK: - Field updates

extension WatchMessageDecoding {

    /// The subset of Watch state a phone message can carry.
    ///
    /// Every field is optional and `nil` means **absent from this message**,
    /// which is distinct from "sent as zero". Strap-state, voice-chat and
    /// workout-command messages carry only their own fields, so an absent
    /// field there must leave the existing value alone. A `liveState` tick
    /// (`isLiveSnapshot`) carries every metric iOS has, so its absent
    /// optional metrics mean "not measured".
    nonisolated struct StateUpdate: Equatable, Sendable {
        var heartRate: Int?
        var hrPercentOfMax: Int?
        var peakHR: Int?
        var elapsedSeconds: Int?
        var distanceMeters: Double?
        /// Written on the Watch from `paceSecPerKm` when the phone sends it,
        /// else the phone's own `paceDisplay`.
        var paceDisplay: String?
        var alpha1: Double?
        /// Named on the Watch from `bandCode` when the phone sends a code
        /// this build knows, else the phone's own `band` wording.
        var band: String?
        var sportLabel: String?
        var cadenceSpm: Double?
        var elevationGainMeters: Double?
        var targetZone: Int?
        var unitsPreference: String?
        var displayOnlyMode: Bool?
        var isPaused: Bool?
        var autoPaused: Bool?
        var isRecording: Bool?
        var voiceChatStateLabel: String?
        /// When the iPhone sent this state, in seconds since 1970.
        var sentAt: Double?
        /// The iPhone's `Sport` raw value, for the Watch's own workout session.
        var sportRaw: String?
        /// True for a `liveState` tick: a whole snapshot, not a partial update.
        var isLiveSnapshot = false
    }

    /// Reads the loosely-typed payload into a typed update.
    ///
    /// A value of the wrong type is treated as absent rather than coerced. The
    /// payload crosses a process boundary from a separately-versioned iOS
    /// build, so a type mismatch means the two sides disagree about the schema
    /// — and guessing at intent there is how a stale field silently overwrites
    /// a good one.
    nonisolated static func decode(_ message: [String: Any]) -> StateUpdate {
        var update = decodedMetrics(message)
        update.targetZone = bounded(message["targetZone"] as? Int, Bounds.targetZone)
        update.unitsPreference = message["units"] as? String
        update.displayOnlyMode = message["displayOnlyMode"] as? Bool
        update.isPaused = message["isPaused"] as? Bool
        update.autoPaused = message["autoPaused"] as? Bool
        update.isRecording = message["isRecording"] as? Bool
        update.voiceChatStateLabel = message["voiceChatState"] as? String
        update.sentAt = message["ts"] as? Double
        update.sportRaw = message["sport"] as? String
        update.isLiveSnapshot = message["type"] as? String == "liveState"
        return update
    }

    /// The workout metrics half of `decode`; the session-state fields are
    /// left at their defaults for `decode` to fill.
    nonisolated private static func decodedMetrics(_ message: [String: Any]) -> StateUpdate {
        StateUpdate(
            heartRate: bounded(message["heartRate"] as? Int, Bounds.heartRate),
            hrPercentOfMax: bounded(message["hrPercentOfMax"] as? Int, Bounds.percentOfMax),
            peakHR: bounded(message["peakHR"] as? Int, Bounds.peakHR),
            elapsedSeconds: bounded(message["elapsedSec"] as? Int, Bounds.elapsedSeconds),
            distanceMeters: bounded(message["distanceMeters"] as? Double, Bounds.distanceMeters),
            paceDisplay: paceDisplay(message),
            alpha1: currentAlpha1(message),
            band: currentBand(message),
            sportLabel: (message["sport"] as? String).map(sportLabel(fromRaw:)),
            cadenceSpm: bounded(message["cadenceSpm"] as? Double, Bounds.cadenceSpm),
            elevationGainMeters: bounded(message["elevationGainMeters"] as? Double, Bounds.elevationGainMeters)
        )
    }

    /// What each number from the phone may be. The phone is a separately
    /// versioned build, so a value outside these — or a `Double` that is not
    /// finite, which no closed range contains — is treated as absent, like a
    /// value of the wrong type, rather than shown or passed to `Int(...)`,
    /// which traps on a non-finite or huge `Double`.
    nonisolated enum Bounds {
        /// bpm a person can have; 0 is not a reading.
        static let heartRate: ClosedRange<Int> = 25 ... 250
        /// 0 before the first beat of the workout.
        static let peakHR: ClosedRange<Int> = 0 ... 250
        /// Heart rate as a percentage of the user's max; over 100 is possible.
        static let percentOfMax: ClosedRange<Int> = 0 ... 200
        static let elapsedSeconds: ClosedRange<Int> = 0 ... Int.max
        /// Up to 10,000 km.
        static let distanceMeters: ClosedRange<Double> = 0 ... 10_000_000
        /// DFA α1 sits near 0.5–1.5 in exercise; 3 leaves room for noise.
        static let alpha1: ClosedRange<Double> = 0 ... 3
        /// Steps or strokes per minute.
        static let cadenceSpm: ClosedRange<Double> = 0 ... 300
        /// Climb of up to 100 km.
        static let elevationGainMeters: ClosedRange<Double> = 0 ... 100_000
        /// The five heart-rate zones.
        static let targetZone: ClosedRange<Int> = 1 ... 5
    }

    /// `value` when `range` contains it, else nil. A NaN or infinite `Double`
    /// is never contained, so this is also the finite check.
    nonisolated static func bounded<Value: Comparable>(_ value: Value?, _ range: ClosedRange<Value>) -> Value? {
        guard let value, range.contains(value) else { return nil }
        return value
    }

    /// α1 from the message, when the phone says it is current. A phone that
    /// sends `alpha1Status` marks a value it has stopped computing (strap
    /// silent, window refilling, fit rejected) with anything but "ok"; such a
    /// value is dropped rather than shown as live. A phone build that predates
    /// the status sends none, and its `alpha1` is taken as sent.
    nonisolated static func currentAlpha1(_ message: [String: Any]) -> Double? {
        guard alpha1IsCurrent(message) else { return nil }
        return bounded(message["alpha1"] as? Double, Bounds.alpha1)
    }

    /// The band to show beside `currentAlpha1`: "—" when the phone says its
    /// α1 is not current.
    nonisolated private static func currentBand(_ message: [String: Any]) -> String? {
        guard alpha1IsCurrent(message) else { return bandLabel(fromCode: "unknown") }
        return (message["bandCode"] as? String).flatMap(bandLabel(fromCode:)) ?? message["band"] as? String
    }

    nonisolated private static func alpha1IsCurrent(_ message: [String: Any]) -> Bool {
        guard let status = message["alpha1Status"] as? String else { return true }
        return status == "ok"
    }

    /// The iPhone's `LiveDFAAnalyzer.Band` raw value → the band's name in the
    /// Watch's language. Nil for a code this build doesn't know, so the
    /// phone's own wording is shown instead.
    nonisolated static func bandLabel(fromCode code: String) -> String? {
        switch code {
        case "unknown": "—"
        case "belowAeT": String(localized: "Easy")
        case "nearAeT": String(localized: "Threshold")
        case "aboveVT2": String(localized: "Very Hard")
        default: nil
        }
    }

    /// The pace in the Watch's language: from `paceSecPerKm` per mile or
    /// per kilometre as `units` says, else the phone's `paceDisplay`.
    nonisolated private static func paceDisplay(_ message: [String: Any]) -> String? {
        guard let secPerKm = message["paceSecPerKm"] as? Double else { return message["paceDisplay"] as? String }
        return pace(secPerKm: secPerKm, imperial: message["units"] as? String == "imperial")
    }

    /// "5:12 /km" or "8:22 /mi", minutes and seconds in the Watch locale's
    /// digits. Nil for a pace that is not a positive finite number.
    nonisolated static func pace(secPerKm: Double, imperial: Bool) -> String? {
        guard secPerKm.isFinite, secPerKm > 0 else { return nil }
        let perUnit = imperial ? secPerKm * 1.609344 : secPerKm
        let time = Duration.seconds(Int(min(perUnit, 86_400).rounded())).formatted(.time(pattern: .minuteSecond).locale(.current))
        return imperial ? String(localized: "\(time) /mi") : String(localized: "\(time) /km")
    }

    /// A refused control message, worded in the Watch's language from the
    /// phone's `errorCode`. Nil for a code this build doesn't know, so the
    /// phone's own `error` wording is shown instead. `sport` is the `Sport`
    /// raw value the Watch sent.
    nonisolated static func refusalText(code: String, sport: String?) -> String? {
        switch code {
        case "phoneNotReady": String(localized: "Phone not ready")
        case "unknownMessage": String(localized: "Unknown message")
        case "unknownSport": String(localized: "Unknown sport: \(sport ?? "")")
        case needsUnlockCode: String(localized: "Open Emuqu on your iPhone to subscribe or unlock it.")
        case "strapBusy": String(localized: "The strap is currently used by another session. Stop it first.")
        case "workoutInProgress": String(localized: "A workout is already recording on your iPhone.")
        default: nil
        }
    }

    /// The phone's `errorCode` for a user its paywall would stop.
    nonisolated static let needsUnlockCode = "needsUnlock"

    /// The status line for the phone's answer to a control message:
    /// `successStatus` when it accepted. A refusal is worded on the Watch from
    /// the phone's `errorCode`, so it reads in the Watch's language; a phone
    /// build without codes is quoted as it worded it. Refusals are prefixed
    /// "iPhone:" to say which device answered, except the unlock prompt, which
    /// already names the iPhone.
    nonisolated static func controlReplyStatus(_ reply: [String: Any], sport: String?, successStatus: String) -> String {
        guard !(reply["ok"] as? Bool ?? false) else { return successStatus }
        let code = reply["errorCode"] as? String
        if code == needsUnlockCode, let prompt = refusalText(code: needsUnlockCode, sport: sport) { return prompt }
        let worded = code.flatMap { refusalText(code: $0, sport: sport) }
        let err = worded ?? (reply["error"] as? String) ?? String(localized: "unknown error")
        return String(localized: "iPhone: \(err)")
    }

    /// The iPhone's `Sport` raw value → the same localized name the iPhone
    /// shows (`Sport.localizedName`). An unknown raw value falls back to a
    /// title-cased form: `"new_sport"` → `"New Sport"`.
    nonisolated static func sportLabel(fromRaw raw: String) -> String {
        switch raw {
        case "run": String(localized: "Run")
        case "trail_run": String(localized: "Trail Run")
        case "walk": String(localized: "Walk")
        case "hike": String(localized: "Hike")
        case "bike": String(localized: "Ride")
        case "indoor_bike": String(localized: "Indoor Ride")
        case "treadmill": String(localized: "Treadmill")
        case "row": String(localized: "Row")
        case "air_bike": String(localized: "Air Bike")
        case "crossfit": String(localized: "CrossFit")
        default: raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

// MARK: - Recording transitions

extension WatchMessageDecoding {

    /// What a change in `isRecording` requires the Watch to do.
    ///
    /// The Watch must own a running `HKWorkoutSession` for the whole workout or
    /// watchOS suspends the app when the screen darkens, dropping the session
    /// and offering a NEW workout on reopen. So
    /// this is driven off `isRecording` rather than the mode-gated
    /// `startWorkout` message, which also makes it re-arm after an app relaunch
    /// mid-workout when the `requestCurrentState` reply carries
    /// `isRecording: true`.
    enum RecordingTransition: Equatable {
        /// No `isRecording` in the message, or no change.
        case none
        /// false → true. Start the local workout session.
        case started
        /// true → false. Stop it, and show the completion banner.
        case stopped
    }

    nonisolated static func recordingTransition(wasRecording: Bool, update: StateUpdate) -> RecordingTransition {
        guard let now = update.isRecording else { return .none }
        if now, !wasRecording { return .started }
        if !now, wasRecording { return .stopped }
        return .none
    }

    /// Whether the "Save & Done" banner should be showing after this message.
    ///
    /// Set on a true → false transition, cleared when a new workout starts. A
    /// message that does not carry `isRecording` leaves it as it was.
    nonisolated static func justCompleted(current: Bool, wasRecording: Bool, update: StateUpdate) -> Bool {
        switch recordingTransition(wasRecording: wasRecording, update: update) {
        case .stopped: true
        case .started: false
        case .none: current
        }
    }

    /// Whether an in-flight "start workout" request should be considered
    /// answered by this message.
    ///
    /// iOS confirming `isRecording: true` is the confirmation — clearing the
    /// spinner here rather than on the 10 s timeout prevents a stale overlay if
    /// the user navigates back to the Start screen before the timeout fires.
    nonisolated static func clearsStartWorkoutRequest(update: StateUpdate) -> Bool {
        update.isRecording == true
    }

    /// Whether an in-flight voice-chat request should be considered answered.
    ///
    /// Any non-idle lifecycle state means the conversation actually started.
    nonisolated static func clearsVoiceChatRequest(update: StateUpdate) -> Bool {
        guard let state = update.voiceChatStateLabel else { return false }
        return state != "idle"
    }
}

// MARK: - Ending the Watch session without the iPhone

extension WatchMessageDecoding {

    /// How long the Watch keeps its workout session with no message at all
    /// from the iPhone app. A recording iPhone sends its state every second
    /// (live message or application context), and the Watch pulls it again
    /// whenever it comes back to the foreground, so half an hour of silence
    /// means the iPhone app is gone — closed, crashed, or the iPhone left far
    /// behind. Long enough that a slow context delivery while the wrist is
    /// down never ends a live workout's session; short enough that a Watch
    /// left alone does not hold the heart-rate sensor and the workout
    /// indicator for hours. The session starts again on the iPhone's next
    /// message if it is still recording.
    nonisolated static let phoneSilenceLimit: TimeInterval = 30 * 60

    /// How often the running session checks for that silence.
    nonisolated static let phoneSilenceCheckInterval: Duration = .seconds(60)

    nonisolated static func phoneSilenceExceeded(lastContact: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastContact) > phoneSilenceLimit
    }

    /// Whether the wrist Stop ends the Watch's own session at once. With the
    /// iPhone reachable, the iPhone stops the workout and its answer ends the
    /// session, as for a stop from the iPhone. Unreachable, the stop is only
    /// queued, and the session would run until the iPhone app next opened.
    nonisolated static func endsSessionOnWristStop(phoneReachable: Bool) -> Bool {
        !phoneReachable
    }
}

// MARK: - Typed commands

extension WatchMessageDecoding {

    /// The `type` field's command verbs, plus the rule for whether each is
    /// honoured in the current mode.
    nonisolated enum Command: Equatable, Sendable {
        case startWorkout
        case stopWorkout
        case strapState(connected: Bool?, deviceName: String?)
        /// A live-metrics tick. Its fields are the whole message, so there is
        /// nothing to do beyond applying them.
        case liveState
        /// A voice-chat lifecycle push, applied through `voiceChatStateLabel`.
        case voiceChatState
        /// A coach alert's wrist haptic: `urgent` for a strap drop or a
        /// user-set threshold, and when the iPhone fired it (seconds since
        /// 1970), nil from a phone that left it out.
        case coachAlert(urgent: Bool, firedAt: Double?)
        /// Whether the workout that just ended was left unsaved as an
        /// accidental start on the iPhone; false once it is saved there.
        case workoutSaveState(notSaved: Bool)

        /// Unrecognised verb. Carried rather than dropped so a schema drift
        /// between a new iOS build and an old Watch build is visible.
        case unknown(String)
    }

    nonisolated static func command(_ message: [String: Any]) -> Command? {
        guard let raw = message["type"] as? String else { return nil }
        switch raw {
        case "startWorkout": return .startWorkout
        case "stopWorkout": return .stopWorkout
        case "liveState": return .liveState
        case "voiceChatState": return .voiceChatState
        case "coachAlert":
            return .coachAlert(urgent: message["urgent"] as? Bool ?? false, firedAt: message["firedAt"] as? Double)
        case "workoutSaveState": return .workoutSaveState(notSaved: message["notSaved"] as? Bool ?? false)
        case "strapState":
            return .strapState(
                connected: message["strapConnected"] as? Bool,
                deviceName: message["strapDeviceName"] as? String
            )
        default: return .unknown(raw)
        }
    }

    /// Whether a `startWorkout` command should actually start a session.
    ///
    /// Refused in display-only mode. There the Watch's keep-alive session is
    /// started and stopped by the iPhone's `isRecording` alone
    /// (`WatchSessionManager.driveKeepAliveSession`), which starts it for every
    /// recording workout in either mode, and iOS does not send `startWorkout`
    /// at all. Reaching here in that mode means a stale iOS build or a bug, and
    /// refusing it keeps such a message from starting a session while the
    /// iPhone is not recording. In legacy mode the message starts the session
    /// as soon as iOS asks, ahead of the first recording tick.
    nonisolated static func shouldStartWorkout(for command: Command, displayOnlyMode: Bool) -> Bool {
        command == .startWorkout && !displayOnlyMode
    }

    /// How long after the iPhone fired a coach alert its wrist haptic still
    /// plays. A queued delivery can land minutes later, when a buzz no longer
    /// marks the moment it was about.
    nonisolated static let coachAlertMaxAge: TimeInterval = 15

    /// Whether a coach alert fired at `firedAt` (seconds since 1970) still
    /// plays at `now`. One without a time, or one stamped more than
    /// `coachAlertMaxAge` either side of `now`, does not: a Watch whose clock
    /// disagrees that much cannot tell a fresh alert from a stale one.
    nonisolated static func playsCoachAlert(firedAt: Double?, now: Double) -> Bool {
        guard let firedAt else { return false }
        return abs(now - firedAt) <= coachAlertMaxAge
    }
}

// MARK: - Message ordering and queued intents

extension WatchMessageDecoding {

    /// How far ahead of this Watch's clock the newest applied send time may
    /// lie before it is taken to come from an iPhone clock that has since
    /// stepped back (a manual time change, an NTP correction). The Watch takes
    /// its time from the paired iPhone, so in normal use the two agree to well
    /// under this.
    nonisolated static let maxSendTimeLead: TimeInterval = 60

    /// Whether a message the iPhone sent at `sentAt` (seconds since 1970) is
    /// to be applied, given the newest send time already applied. The iPhone
    /// sends on three channels that arrive in no set order, so one sent
    /// before the newest applied is stale and dropped whole. A newest send
    /// time more than `maxSendTimeLead` ahead of `now` no longer orders
    /// anything: the iPhone's clock went back, and without this every later
    /// message would be dropped until the clock caught up.
    nonisolated static func isCurrent(sentAt: Double, newestApplied: Double, now: Double) -> Bool {
        sentAt >= newestApplied || newestApplied > now + maxSendTimeLead
    }

    /// Whether a not-recording report the iPhone sent at `sentAt` was sent
    /// before the iPhone opened this app for its workout (`launchedAt`, both
    /// seconds since 1970). A context queued before the start is delivered
    /// first on activation, and says nothing about the workout the iPhone
    /// just started. An undated report, or one with no launch to compare,
    /// is not.
    nonisolated static func predatesPhoneLaunch(sentAt: Double?, launchedAt: Double?) -> Bool {
        guard let sentAt, let launchedAt else { return false }
        return sentAt < launchedAt
    }

    /// The `type` of a Watch End request.
    nonisolated static let stopIntentType = "stopWorkoutFromWatch"

    /// True when queuing a request of `payloadType` would replace a queued End
    /// the iPhone may still act on: `pending` (the context this Watch last
    /// queued) is an End that has not expired at `now`, the new request is not
    /// another End, and the iPhone was last known to be recording. Once the
    /// iPhone has reported the workout stopped, the End has done its job and
    /// nothing is held back for it.
    nonisolated static func wouldDisplaceQueuedStop(
        payloadType: String?, pending: [String: Any], phoneRecording: Bool, now: Double
    ) -> Bool {
        guard phoneRecording,
              pending["type"] as? String == stopIntentType,
              payloadType != stopIntentType,
              let expiresAt = pending["expiresAt"] as? Double else { return false }
        return expiresAt > now
    }
}

// MARK: - Workout configuration

extension WatchMessageDecoding {

    /// The Watch's workout configuration for the iPhone's `Sport` raw value:
    /// the activity and location watchOS shows, which also turn on
    /// sport-specific collection such as GPS distance. An unknown or missing
    /// sport is `.other` / `.unknown`, which turns on none.
    nonisolated static func workoutConfiguration(forSport sportRaw: String?) -> HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        let (activity, location) = workoutActivityAndLocation(forSport: sportRaw)
        configuration.activityType = activity
        configuration.locationType = location
        return configuration
    }

    /// The iPhone's `Sport` raw values → HealthKit activity and location. The
    /// iPhone opens the Watch app with the same pairs
    /// (`WatchWorkoutLaunch.activityAndLocation`); a test holds the two equal.
    nonisolated static func workoutActivityAndLocation(
        forSport sportRaw: String?
    ) -> (HKWorkoutActivityType, HKWorkoutSessionLocationType) {
        switch sportRaw {
        case "run", "trail_run": (.running, .outdoor)
        case "treadmill": (.running, .indoor)
        case "walk": (.walking, .outdoor)
        case "hike": (.hiking, .outdoor)
        case "bike": (.cycling, .outdoor)
        case "indoor_bike", "air_bike": (.cycling, .indoor)
        case "row": (.rowing, .indoor)
        case "crossfit": (.crossTraining, .indoor)
        default: (.other, .unknown)
        }
    }
}

// MARK: - Heart-rate zone

extension WatchMessageDecoding {

    /// The heart-rate zone (1–5) for a percentage of the user's max heart
    /// rate, on the iPhone's `HRZone.classify` buckets: 50–60, 60–70, 70–80,
    /// 80–90 and 90 % and over. Nil below 50 %, which is no zone at all.
    nonisolated static func heartRateZone(percentOfMax pct: Int) -> Int? {
        switch pct {
        case ..<50: nil
        case 50 ..< 60: 1
        case 60 ..< 70: 2
        case 70 ..< 80: 3
        case 80 ..< 90: 4
        default: 5
        }
    }
}

// MARK: - Strap heart-rate packets

extension WatchMessageDecoding {

    /// One Heart Rate Measurement (characteristic 2A37) notification from a
    /// strap paired to the Watch.
    nonisolated struct StrapMeasurement: Equatable, Sendable {
        /// Nil when the packet carries no real beat: a sensor that reports
        /// contact and has lost it, or a rate of 0. Shown, either would read
        /// as a live "0".
        let heartRate: Int?
        /// Whole milliseconds, in the packet's order.
        let rrMillis: [Double]
    }

    /// Decodes a 2A37 packet as the iPhone's `HeartRateMeasurement.parse`
    /// does, so a workout fed by the Watch's strap path gets the intervals the
    /// phone's own path would: each 1/1024 s interval is rounded to whole
    /// milliseconds exactly as there, and the intervals of a packet with no
    /// usable rate are kept. Nil for a packet too short for what its flags
    /// declare.
    ///
    /// Layout
    ///   • byte 0  : flags — bit 0 rate width (0 = uint8, 1 = uint16),
    ///               bit 1 sensor contact detected, bit 2 contact supported,
    ///               bit 3 energy expended present, bit 4 RR present
    ///   • the rate, 1 or 2 bytes little-endian
    ///   • energy expended, 2 bytes, when flagged (unused)
    ///   • RR intervals, 2 bytes each little-endian, in 1/1024 s, when flagged
    nonisolated static func strapMeasurement(_ data: Data) -> StrapMeasurement? {
        let bytes = [UInt8](data)
        guard let flags = bytes.first else { return nil }
        let wide = flags & 0b0000_0001 != 0
        guard bytes.count >= (wide ? 3 : 2) else { return nil }
        let rate = wide ? Int(bytes[1]) | (Int(bytes[2]) << 8) : Int(bytes[1])
        var offset = wide ? 3 : 2
        if flags & 0b0000_1000 != 0 {
            guard offset + 2 <= bytes.count else { return nil }
            offset += 2
        }
        let rr = flags & 0b0001_0000 != 0 ? rrMillis(in: bytes, from: offset) : []
        let realBeat = rate > 0 && !lostContact(flags)
        return StrapMeasurement(heartRate: realBeat ? rate : nil, rrMillis: rr)
    }

    /// Contact is supported (bit 2) but not detected (bit 1).
    nonisolated private static func lostContact(_ flags: UInt8) -> Bool {
        flags & 0b0000_0100 != 0 && flags & 0b0000_0010 == 0
    }

    /// Each 1/1024 s interval in whole milliseconds, rounded as the iPhone's
    /// parser (and the Polar SDK before it) rounds.
    nonisolated private static func rrMillis(in bytes: [UInt8], from start: Int) -> [Double] {
        var result: [Double] = []
        var offset = start
        while offset + 1 < bytes.count {
            let raw = Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
            result.append(Double((Float(raw) / 1024.0 * 1000.0).rounded()))
            offset += 2
        }
        return result
    }
}
