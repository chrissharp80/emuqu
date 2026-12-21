import Foundation
// `@preconcurrency`: WCSession and its delegate closures predate Sendable.
@preconcurrency import WatchConnectivity

// The `WCSessionDelegate` conformance. Every method here is a callback
// from the framework; the bridge itself is what the app calls into.

// MARK: - WCSessionDelegate

extension WatchConnectivityBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        // No no-Watch cache to clear or mark: iOS activates
        // unconditionally and Apple's framework emits whatever it emits.

        // Start / stop commands issued before activation went out now.
        sendHeldDualChannelMessages()

        // Push the current strap state to the Watch as the very first
        // thing iOS does after activation. The change observation set up
        // by `mirrorStrapState(from:)` only fires when something CHANGES; on a
        // cold launch with the strap already connected and stable, no
        // event fires and the Watch was sitting in "no strap" state
        // forever even though iOS knew otherwise. This call closes the
        // gap: every WCSession activation triggers a fresh push.
        Task { @MainActor in
            self.onWCSessionActivated?()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        // Reset the send-timeout circuit breaker when the
        // Watch becomes reachable again. iOS's `isReachable` flips can
        // come from the Watch app foregrounding, the Watch itself
        // waking, or the framework re-establishing the IDS channel —
        // any of which means `sendMessage` should work again.
        let reachable = session.isReachable
        if reachable {
            Self.resetTimeoutCount()
        }
        guard !reachable else { return }
        Task { @MainActor in
            // Wrist HR arrives only over the live channel; once it is gone,
            // the last reading is no longer current.
            self.latestWatchHR = nil
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let typeRaw = (message["type"] as? String) ?? "unknown"
        guard let payload = Self.plistData(message) else { return }
        Task { @MainActor in
            debugLog("[WatchBridge] didReceiveMessage type=\(typeRaw)")
            self.handleIncoming(Self.plistDictionary(payload))
        }
    }

    /// Reply-handler variant. The Watch uses this when it wants a round-trip
    /// confirmation — start / stop requests use it so the UI can show a real
    /// error ("Strap not connected") instead of silent optimism. For
    /// fire-and-forget messages the Watch still uses the non-reply path.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let typeRaw = (message["type"] as? String) ?? "unknown"
        let reply = WCReplyBox(replyHandler)
        guard let payload = Self.plistData(message) else {
            Task { @MainActor in reply.send(Self.refusalReply(.unknownMessage)) }
            return
        }
        Task { @MainActor in
            debugLog("[WatchBridge] didReceiveMessage(reply) type=\(typeRaw)")
            reply.send(self.handleIncomingWithReply(Self.plistDictionary(payload)))
        }
    }

    /// Handle the `transferUserInfo` channel. The current Watch app sends to
    /// iOS with `sendMessage` and queues with `updateApplicationContext`, so
    /// nothing arrives here from it today. A user-info transfer is delivered
    /// whenever the iOS app next wakes, so it gets the same checks as a queued
    /// application context (`acceptsQueuedIntent`) before it is routed through
    /// `handleIncoming`.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let typeRaw = (userInfo["type"] as? String) ?? "unknown"
        guard let payload = Self.plistData(userInfo) else { return }
        Task { @MainActor in
            debugLog("[WatchBridge] didReceiveUserInfo type=\(typeRaw)")
            let snapshot = Self.plistDictionary(payload)
            guard self.acceptsQueuedIntent(snapshot) else { return }
            self.handleIncoming(snapshot)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    /// Pick up control intents the Watch queued via `updateApplicationContext`
    /// when the iPhone wasn't reachable at the time. Without this handler,
    /// any Watch tap that arrives while the iPhone is backgrounded is
    /// silently dropped.
    /// Dedupes against the last-processed timestamp of the queued channels
    /// (`acceptsQueuedIntent`), so a context delivered again doesn't fire its
    /// action twice. The live `didReceiveMessage` path records no timestamp:
    /// the Watch sends each intent live or queued, and queues one live only
    /// when the live send reported a failure (`WatchSessionManager`), so the
    /// rare intent that arrives both ways is a second End, Pause, Resume or
    /// acknowledge, which finds its work already done.
    ///
    /// An intent older than `maxQueuedIntentAge`, or past its `expiresAt`, is
    /// dropped: the context is delivered whenever the iPhone app next wakes,
    /// and a Start the user tapped and gave up on must not begin a workout
    /// hours later.
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let payload = Self.plistData(applicationContext) else { return }
        Task { @MainActor in
            let snapshot = Self.plistDictionary(payload)
            guard self.acceptsQueuedIntent(snapshot) else { return }
            self.handleIncoming(snapshot)
        }
    }

    /// Whether a queued Watch intent should still be acted on. Dropped when it
    /// was already processed (its `ts` is not newer than the last one acted
    /// on), is older than `maxQueuedIntentAge`, is past its `expiresAt`, or is
    /// a stop, pause or resume tapped before the workout now recording began:
    /// that tap was meant for an earlier workout and must not end this one.
    /// Only an intent that passes moves the last-processed stamp, so the
    /// stamp means what its name says.
    private func acceptsQueuedIntent(_ snapshot: [String: Any]) -> Bool {
        let ts = (snapshot["ts"] as? Double) ?? 0
        if ts > 0, ts <= lastProcessedContextTimestamp { return false }
        guard !isStale(snapshot, ts: ts) else {
            debugLog("[WatchBridge] dropped a queued Watch intent from \(Int(Date().timeIntervalSince1970 - ts)) s ago", level: .warning)
            return false
        }
        guard !predatesCurrentWorkout(snapshot, ts: ts) else {
            debugLog("[WatchBridge] dropped a queued Watch workout control tapped before this workout started", level: .warning)
            return false
        }
        if ts > 0 { lastProcessedContextTimestamp = ts }
        return true
    }

    /// Past its `expiresAt`, or older than `maxQueuedIntentAge`. A stamped
    /// End is judged by its stamp alone: the Watch keeps it actionable for
    /// 12 h (`WatchSessionManager.queuedStopLifetime`) because its own session
    /// has already ended, and `predatesCurrentWorkout` still drops one tapped
    /// before the workout now recording began.
    private func isStale(_ snapshot: [String: Any], ts: Double) -> Bool {
        if Self.isExpired(snapshot) { return true }
        let typeRaw = snapshot[MessageKey.type.rawValue] as? String
        if typeRaw == MessageType.stopWorkoutFromWatch.rawValue, snapshot["expiresAt"] is Double { return false }
        return Self.isStaleQueuedIntent(ts)
    }

    /// A stop, pause or resume stamped before the recording workout's start.
    private func predatesCurrentWorkout(_ snapshot: [String: Any], ts: Double) -> Bool {
        guard ts > 0, let startedAt = liveWorkoutStartedAt,
              let typeRaw = snapshot[MessageKey.type.rawValue] as? String,
              let type = MessageType(rawValue: typeRaw)
        else { return false }
        let workoutControls: [MessageType] = [.stopWorkoutFromWatch, .pauseWorkoutFromWatch, .resumeWorkoutFromWatch]
        return workoutControls.contains(type) && ts < startedAt.timeIntervalSince1970
    }

    /// How long a queued Watch intent stays actionable: enough to pick up
    /// the iPhone after the Watch says "open iPhone".
    nonisolated private static let maxQueuedIntentAge: TimeInterval = 120

    nonisolated private static func isStaleQueuedIntent(_ ts: Double) -> Bool {
        ts > 0 && Date().timeIntervalSince1970 - ts > maxQueuedIntentAge
    }

    /// The Watch stamps every workout control it queues (start, stop, pause,
    /// resume, acknowledge) with `expiresAt`, seconds since 1970, one minute
    /// after the tap, 12 h for an End (`WatchSessionManager.withQueueExpiry`); past it, the tap
    /// no longer means "now". An intent without the stamp is judged by its
    /// `ts` alone (`isStaleQueuedIntent`).
    nonisolated private static func isExpired(_ snapshot: [String: Any]) -> Bool {
        guard let expiresAt = snapshot["expiresAt"] as? Double else { return false }
        return expiresAt < Date().timeIntervalSince1970
    }

    /// How old a live strap sample may be when it arrives. The Watch sends
    /// them only while the iPhone is reachable, so an older one was held up
    /// in transit and would show a stale heart rate as live.
    nonisolated private static let maxStrapSampleAge: TimeInterval = 5

    private static func isStaleStrapSample(_ message: [String: Any]) -> Bool {
        guard let ts = message["ts"] as? Double else { return false }
        let age = Date().timeIntervalSince1970 - ts
        guard age > maxStrapSampleAge else { return false }
        debugLog("[WatchBridge] dropped a Watch strap sample from \(Int(age)) s ago", level: .info)
        return true
    }

    private func handleIncoming(_ message: [String: Any]) {
        guard let typeRaw = message[MessageKey.type.rawValue] as? String,
              let type = MessageType(rawValue: typeRaw)
        else { return }
        switch type {
        case .watchHRSample:
            if let hr = WatchPayloadBounds.plausibleHeartRate(message[MessageKey.heartRate.rawValue] as? Int) { latestWatchHR = hr }
        case .watchStrapSample:
            handleWatchStrapSample(message)
        case .startVoiceChat:
            debugLog("[WatchBridge] received startVoiceChat from Watch")
            _ = startVoiceChatReply()
        case .requestStrapState:
            onRequestStrapStateFromWatch?()
        case .requestCurrentState:
            replayCachedLiveState()
        case .startWorkoutFromWatch, .stopWorkoutFromWatch, .pauseWorkoutFromWatch, .resumeWorkoutFromWatch, .acknowledgeFinishedFromWatch:
            _ = handleIncomingWithReply(message)
        default:
            break
        }
    }

    /// Push the last live-state snapshot back over the transport, if we have
    /// one. Nothing to do before the first workout tick of the session.
    private func replayCachedLiveState() {
        guard let snapshot = Self.cachedLiveState() else { return }
        wcQueue.async { [weak self] in self?.transportLiveStatePayload(snapshot) }
    }

    /// The Watch can be paired DIRECTLY to a chest strap
    /// (`WatchStrapConnector`). Forward the sample into the same surface
    /// workout integrations read from. Stored so the recorder pipeline can
    /// prefer real strap RRs from the Watch when iOS's own PolarManager isn't
    /// holding the strap connection.
    ///
    /// This batch's RR samples are APPENDED to `pendingWatchStrapRR` so the
    /// recorder can drain a full burst on its next tick. Without the queue,
    /// dense beat periods (3+ samples between two recorder ticks) lose
    /// samples to a simple overwrite.
    ///
    /// The heart rate is this sample's own: nil when it carries none or an
    /// implausible one, so a fresh `latestWatchStrapAt` never presents an
    /// earlier sample's heart rate as current.
    private func handleWatchStrapSample(_ message: [String: Any]) {
        guard !Self.isStaleStrapSample(message) else { return }
        latestWatchStrapHR = WatchPayloadBounds.plausibleHeartRate(message["hr"] as? Int)
        let rrThisBatch = WatchStrapBeat.beats(rrMillis: Self.rrMillis(in: message), sentAt: Self.sentAt(message))
        if !rrThisBatch.isEmpty {
            pendingWatchStrapRRLock.lock()
            pendingWatchStrapRR.append(contentsOf: rrThisBatch)
            // The Watch forwards whenever it holds the strap, workout or not,
            // and only a workout drains the queue. Kept to about the last ten
            // minutes of beats so it cannot grow for hours in between.
            if pendingWatchStrapRR.count > 1_000 {
                pendingWatchStrapRR.removeFirst(pendingWatchStrapRR.count - 1_000)
            }
            pendingWatchStrapRRLock.unlock()
        }
        latestWatchStrapAt = Date()
    }

    /// When the Watch received the sample (`ts`), which is when its beats
    /// end; when it arrived here for a sample without a usable one.
    private static func sentAt(_ message: [String: Any]) -> TimeInterval {
        guard let ts = message["ts"] as? Double, ts.isFinite, ts > 0 else { return Date().timeIntervalSince1970 }
        return ts
    }

    /// WatchConnectivity round-trips numeric arrays as `[Double]` on some
    /// paths and boxed `NSNumber` on others, so both spellings are accepted.
    /// Beats that aren't finite or physiological are dropped here, where they
    /// enter the phone.
    private static func rrMillis(in message: [String: Any]) -> [Double] {
        if let rr = message["rrMillis"] as? [Double] { return WatchPayloadBounds.plausibleRRMillis(rr) }
        guard let rrAny = message["rrMillis"] as? [Any] else { return [] }
        return WatchPayloadBounds.plausibleRRMillis(rrAny.compactMap { ($0 as? Double) ?? ($0 as? NSNumber)?.doubleValue })
    }

    /// The reply every Watch control message produces: `phoneNotReady`
    /// when no handler is wired, the handler's own refusal when it refuses,
    /// or a bare ok.
    ///
    /// Five case bodies in `handleIncomingWithReply` share this
    /// exact shape; inlined, they account for most of that
    /// function's cyclomatic complexity. The start case binds its two
    /// arguments into a matching no-argument closure before calling in, so
    /// every control message shares one reply contract.
    @MainActor
    private func controlReply(_ handler: (() -> WatchControlRefusal?)?, sport: String? = nil) -> [String: Any] {
        guard let handler else { return Self.refusalReply(.phoneNotReady, sport: sport) }
        if let refusal = handler() { return Self.refusalReply(refusal, sport: sport) }
        return [MessageKey.ok.rawValue: true]
    }

    /// A refusal as the Watch reads it: the code it words in its own
    /// language, and the phone's wording for a Watch build without codes.
    static func refusalReply(_ refusal: WatchControlRefusal, sport: String? = nil) -> [String: Any] {
        [
            MessageKey.ok.rawValue: false,
            MessageKey.errorCode.rawValue: refusal.rawValue,
            MessageKey.error.rawValue: refusal.phoneText(sport: sport)
        ]
    }

    /// Reply-producing counterpart. Runs the same intent routing as
    /// `handleIncoming` but returns a reply payload for the Watch to
    /// surface (success or error string). Non-control messages fall
    /// through with `{ok: true}` — stays backwards-compatible if a Watch
    /// build starts using reply handlers for types that don't need them.
    @MainActor
    private func startWorkoutReply(_ message: [String: Any]) -> [String: Any] {
        let sportRaw = (message[MessageKey.sport.rawValue] as? String) ?? "run"
        let zone = message[MessageKey.targetZone.rawValue] as? Int
        debugLog("[WatchBridge] received startWorkoutFromWatch sport=\(sportRaw) zone=\(zone.map(String.init) ?? "nil")")
        let start: (() -> WatchControlRefusal?)? = onStartWorkoutFromWatch.map { handler in
            { handler(sportRaw, zone) }
        }
        return controlReply(start, sport: sportRaw)
    }

    /// The four plain controls are answered here whether or not their
    /// callback is wired yet (`phoneNotReady` when it is not). Sent on to
    /// `handleIncoming` instead, an unwired one came straight back here, and
    /// the two called each other until the stack overflowed.
    private func handleIncomingWithReply(_ message: [String: Any]) -> [String: Any] {
        guard let typeRaw = message[MessageKey.type.rawValue] as? String,
              let type = MessageType(rawValue: typeRaw)
        else { return Self.refusalReply(.unknownMessage) }
        if Self.plainControls.contains(type) {
            debugLog("[WatchBridge] received \(typeRaw)")
            return controlReply(controlHandler(for: type, message: message))
        }
        switch type {
        case .startWorkoutFromWatch:
            return startWorkoutReply(message)
        case .startVoiceChat:
            return startVoiceChatReply()
        case .requestCurrentState:
            return currentStateReply()
        default:
            // Non-control types: just run the existing path.
            handleIncoming(message)
            return [MessageKey.ok.rawValue: true]
        }
    }

    /// The control messages `controlHandler(for:)` maps to a callback.
    private static let plainControls: [MessageType] = [
        .stopWorkoutFromWatch, .pauseWorkoutFromWatch, .resumeWorkoutFromWatch, .acknowledgeFinishedFromWatch
    ]

    /// The four plain stop/pause/resume/acknowledge controls, which differ only
    /// in which callback they invoke; each is handed the time it was tapped
    /// (`tapDate`). Nil for everything else, and
    /// for a control whose callback is not wired yet.
    private func controlHandler(for type: MessageType, message: [String: Any]) -> (() -> WatchControlRefusal?)? {
        switch type {
        case .stopWorkoutFromWatch: return tappedHandler(onStopWorkoutFromWatch, tappedAt: Self.tapDate(message))
        case .pauseWorkoutFromWatch: return tappedHandler(onPauseWorkoutFromWatch, tappedAt: Self.tapDate(message))
        case .resumeWorkoutFromWatch: return tappedHandler(onResumeWorkoutFromWatch, tappedAt: Self.tapDate(message))
        case .acknowledgeFinishedFromWatch: return tappedHandler(onAcknowledgeFinishedFromWatch, tappedAt: Self.tapDate(message))
        default: return nil
        }
    }

    /// A stop or pause callback bound to the tap's time; nil while it is not wired.
    private func tappedHandler(
        _ handler: ((Date?) -> WatchControlRefusal?)?, tappedAt: Date?
    ) -> (() -> WatchControlRefusal?)? {
        guard let handler else { return nil }
        return { handler(tappedAt) }
    }

    /// When the Watch control was tapped: its `ts`, seconds since 1970, which
    /// the Watch stamps on every control it sends live or queues. Nil when it
    /// is missing or not a positive number.
    nonisolated static func tapDate(_ message: [String: Any]) -> Date? {
        guard let ts = message["ts"] as? Double, ts.isFinite, ts > 0 else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    /// The Watch wires a reply handler on the voice-chat tap
    /// so it can surface a definite "Listening on iPhone" state instead of an
    /// optimistic "Chat started" plus silent failure. The handler runs on the
    /// main actor and either refuses (a user the paywall would stop on the
    /// phone gets `.needsUnlock`, as a Watch Start does) or toggles voice chat;
    /// the reply carries the refusal, the missing AI disclaimer, or the
    /// resulting voice-controller state.
    ///
    /// The voice toggle starts an async `start()` — by the time we return it's
    /// typically still `.starting`. The Watch sees the next state pushed via
    /// the live-state path (see `pushVoiceChatState`).
    @MainActor
    private func startVoiceChatReply() -> [String: Any] {
        debugLog("[WatchBridge] received startVoiceChat from Watch (reply path)")
        guard let toggle = onStartVoiceChatFromWatch else { return Self.refusalReply(.phoneNotReady) }
        let refusal = toggle()
        return Self.voiceChatReply(
            refusal: refusal,
            hasAcceptedDisclaimer: assistantViewModel().hasAcceptedDisclaimer,
            stateLabel: voiceConversation().state.watchLabel)
    }

    /// The reply to a Watch voice-chat request: a refusal as every control
    /// message words it, `needsDisclaimer` while the AI disclaimer has not
    /// been accepted on the phone, or the voice-controller state.
    static func voiceChatReply(refusal: WatchControlRefusal?, hasAcceptedDisclaimer: Bool, stateLabel: String) -> [String: Any] {
        if let refusal { return refusalReply(refusal) }
        guard hasAcceptedDisclaimer else { return [MessageKey.ok.rawValue: false, "needsDisclaimer": true] }
        return [MessageKey.ok.rawValue: true, "voiceChatState": stateLabel]
    }

    /// The Watch relaunched (or foregrounded) and is asking
    /// whether a workout is live. Replying with the cached live-state snapshot
    /// directly makes restoration a single round-trip — the Watch feeds this
    /// straight into `apply()`, flips `isRecording`, jumps to the live screen,
    /// and re-arms its keep-alive HKWorkoutSession. When nothing is cached (no
    /// workout since launch) we reply with an explicit isRecording:false so
    /// the Watch correctly shows the Start screen.
    @MainActor
    private func currentStateReply() -> [String: Any] {
        debugLog("[WatchBridge] received requestCurrentState from Watch")
        if var snapshot = Self.cachedLiveState() {
            snapshot[MessageKey.type.rawValue] = MessageType.liveState.rawValue
            snapshot[MessageKey.ok.rawValue] = true
            return snapshot
        }
        return [
            MessageKey.ok.rawValue: true,
            MessageKey.type.rawValue: MessageType.liveState.rawValue,
            MessageKey.isRecording.rawValue: false
        ]
    }

    /// Push the voice-chat lifecycle state to the Watch so
    /// the wrist UI mirrors what the iPhone is doing (idle / listening
    /// / speaking / etc.). Called by `VoiceConversationController` on
    /// every state transition. Routes through `sendMessage` for live
    /// freshness; falls back to `transferUserInfo` for reliable delivery
    /// when the Watch is unreachable or the live send fails, so each state
    /// is delivered once. The Watch drops a state older than the last it
    /// applied, by `ts`.
    @MainActor
    func pushVoiceChatState(_ stateLabel: String) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let payload: [String: any Sendable] = [
            "type": "voiceChatState",
            "voiceChatState": stateLabel,
            "ts": Date().timeIntervalSince1970
        ]
        guard session.isReachable else {
            Self.transferLatestUserInfo(payload, on: session)
            return
        }
        // `@Sendable`: WatchConnectivity calls the error handler on its own
        // queue, and a closure inheriting this method's main-actor
        // isolation asserts main at entry. A failure is expected when the
        // Watch app isn't in the foreground; the state is then queued,
        // replacing an older queued state (`transferLatestUserInfo`).
        session.sendMessage(payload, replyHandler: nil) { @Sendable _ in
            WatchConnectivityBridge.transferLatestUserInfo(payload, on: WCSession.default)
        }
    }

    /// Asks the Watch to play a coach alert's wrist haptic
    /// (`WorkoutVoiceCoach.dispatch`). Live `sendMessage` when the Watch is
    /// reachable, else, or when that send fails, one queued
    /// `transferUserInfo`, so the haptic plays once. The Watch plays it only
    /// within a few seconds of `firedAt`: a buzz that lands later no longer
    /// marks the moment it was about. So the queued alert replaces any coach
    /// alert still queued (`transferLatestUserInfo`): through a long stretch
    /// out of reach at most one waits, the newest, rather than every alert of
    /// the stretch reaching the Watch at once, all too old to play.
    @MainActor
    func sendCoachAlertHaptic(urgent: Bool) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let payload: [String: any Sendable] = [
            MessageKey.type.rawValue: MessageType.coachAlert.rawValue,
            "urgent": urgent,
            "firedAt": Date().timeIntervalSince1970
        ]
        guard session.isReachable else {
            Self.transferLatestUserInfo(payload, on: session)
            return
        }
        session.sendMessage(payload, replyHandler: nil) { @Sendable _ in
            WatchConnectivityBridge.transferLatestUserInfo(payload, on: WCSession.default)
        }
    }
}

extension WatchConnectivityBridge {
    /// WatchConnectivity payloads are property lists, so they round-trip
    /// through `Data` losslessly; `Data` is `Sendable` where `[String: Any]`
    /// is not, which is what lets a delegate callback hand the payload to
    /// the main actor. Nil (logged) for a payload that is not a property
    /// list: the message is dropped rather than handled as an empty one.
    nonisolated static func plistData(_ dictionary: [String: Any]) -> Data? {
        do {
            return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        } catch {
            debugLog("[WatchBridge] payload is not a property list, dropping it: \(error)", level: .warning)
            return nil
        }
    }

    nonisolated static func plistDictionary(_ data: Data) -> [String: Any] {
        do {
            return try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] ?? [:]
        } catch {
            debugLog("[WatchBridge] payload failed to decode: \(error)", level: .warning)
            return [:]
        }
    }
}

/// WatchConnectivity's reply handler may be called from any queue, but the
/// SDK does not declare it `Sendable`; this box carries it to the main actor,
/// where the reply is computed, and back. Answering asynchronously keeps the
/// WatchConnectivity delegate queue free while the main actor is busy.
private struct WCReplyBox: @unchecked Sendable {
    private let handler: ([String: Any]) -> Void
    init(_ handler: @escaping ([String: Any]) -> Void) { self.handler = handler }
    func send(_ reply: [String: Any]) { handler(reply) }
}
