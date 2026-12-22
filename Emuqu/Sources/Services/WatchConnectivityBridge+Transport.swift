import Combine
import Foundation
import os
import WatchConnectivity

// Getting live state to the Watch off the main actor on wcQueue: the user-info
// queueing rule, the live tick by sendMessage with the application context as
// fallback, and the send-timeout circuit breaker.

// MARK: - Superseded user-info transfers

extension WatchConnectivityBridge {
    /// Queues `payload` with `transferUserInfo`, first cancelling any queued
    /// transfer it supersedes (`userInfoSupersedes`). User-info transfers are
    /// all delivered, in order, when the Watch app next runs; without this, a
    /// Watch app that had not run for many workouts received every start and
    /// stop since and replayed them, starting and stopping workout sessions
    /// for workouts long over, with a lone start able to leave one running.
    nonisolated static func transferLatestUserInfo(_ payload: [String: any Sendable], on session: WCSession) {
        let type = payload[MessageKey.type.rawValue] as? String
        for transfer in session.outstandingUserInfoTransfers
        where userInfoSupersedes(type, queued: transfer.userInfo[MessageKey.type.rawValue] as? String) {
            transfer.cancel()
        }
        session.transferUserInfo(payload)
    }

    /// Whether a new user-info transfer of type `type` makes a queued one of
    /// type `queued` pointless. Each of these carries the whole current state
    /// of one thing, so only the newest matters: the workout (a start or a
    /// stop), the strap, and the voice chat. A coach alert replaces a queued
    /// coach alert too: the Watch plays one only within a few seconds of when
    /// it fired (`WatchMessageDecoding.playsCoachAlert`), so the older one
    /// would reach it too late to play. A save state replaces a queued one:
    /// only whether the workout is now saved matters. Any other type, or none, is never
    /// superseded.
    nonisolated static func userInfoSupersedes(_ type: String?, queued: String?) -> Bool {
        guard let type, let queued else { return false }
        let workout: Set<String> = [MessageType.startWorkout.rawValue, MessageType.stopWorkout.rawValue]
        if workout.contains(type) { return workout.contains(queued) }
        let replacesItsOwnType: Set<String> = [
            MessageType.strapState.rawValue, "voiceChatState", MessageType.coachAlert.rawValue,
            MessageType.workoutSaveState.rawValue
        ]
        return replacesItsOwnType.contains(type) && queued == type
    }
}

// MARK: - Live state sends

extension WatchConnectivityBridge {
    /// One `sendMessage` for a live tick. A Watch build that replies
    /// (`WatchLiveStateCapability.repliesToLiveState`) gets one reply-carrying
    /// send at a time (`WatchLiveStateSendGate`); ticks while it is out go by
    /// the context write alone. An older Watch build gets today's send with no
    /// reply handler, guarded by the timeout breaker.
    nonisolated func sendLiveStateMessage(_ payload: [String: any Sendable], on session: WCSession) {
        let capability = WatchLiveStateCapability.from(watchContext: session.receivedApplicationContext)
        switch WatchLiveStateSendGate.inFlight.withLock({ $0.admit(capability) }) {
        case .withoutReply:
            session.sendMessage(payload, replyHandler: nil) { [weak self] error in
                self?.fallBackToContext(payload, after: error)
            }
        case .awaitingReply:
            sendAwaitingReply(payload, on: session)
        case .heldForReply:
            return
        }
    }

    /// Exactly one of the two handlers runs (WCSession.h, `sendMessage`), so
    /// each settles the gate once.
    nonisolated func sendAwaitingReply(_ payload: [String: any Sendable], on session: WCSession) {
        session.sendMessage(payload, replyHandler: { _ in
            WatchLiveStateSendGate.inFlight.withLock { $0.settle() }
        }, errorHandler: { [weak self] error in
            WatchLiveStateSendGate.inFlight.withLock { $0.settle() }
            self?.fallBackToContext(payload, after: error)
        })
    }
}

// MARK: - Live tick transport

@MainActor
extension WatchConnectivityBridge {
    /// Queue-isolated transport. Running on `wcQueue`, never main.
    /// Repeated sendMessage timeouts trip a short-term circuit breaker
    /// (`WatchSendTimeoutBreaker`). iOS occasionally reports
    /// `isReachable = true` for a fraction of a second when the Watch is
    /// actually unreachable (during init, after wake, when the Watch app was
    /// force-quit). Each `sendMessage` then waits the framework's full timeout
    /// and fires `WCErrorCodeMessageReplyTimedOut` (7012) — visible in the user's console
    /// as 5–10 timeout pairs in a row, plus the framework's own internal logs
    /// we can't suppress. While the breaker is open we skip `sendMessage`
    /// entirely; the fallback `updateApplicationContext` path still gets the
    /// latest snapshot. It closes when reachability flips back to true
    /// (delegate callback resets it) or when its cooldown runs out, so a Watch
    /// that stays reachable through a long workout gets live updates again
    /// after a few scattered timeouts.
    /// Wrapped in `OSAllocatedUnfairLock` so concurrent
    /// `transportLiveStatePayload` invocations can't race on it.
    /// A per-process static; `bumpTimeoutCount` returns the new count for
    /// logging.
    nonisolated private static let timeoutBreaker = OSAllocatedUnfairLock(initialState: WatchSendTimeoutBreaker())

    nonisolated private static var isCircuitOpen: Bool {
        let now = Date()
        return timeoutBreaker.withLock { $0.isOpen(at: now) }
    }

    @discardableResult
    nonisolated private static func bumpTimeoutCount() -> Int {
        let now = Date()
        return timeoutBreaker.withLock { breaker in
            breaker.noteTimeout(at: now)
            return breaker.timeouts
        }
    }

    nonisolated static func resetTimeoutCount() {
        timeoutBreaker.withLock { $0 = WatchSendTimeoutBreaker() }
    }

    /// While a workout is recording, ALWAYS persist the snapshot
    /// to applicationContext (in addition to the fast sendMessage path), not
    /// just on the unreachable/failure branch. That is the persistent channel
    /// WCSession delivers on activation: a Watch app suspended/killed when the
    /// screen darkened restores the live session the instant it relaunches,
    /// instead of sitting on the Start screen offering a new workout.
    /// `updateApplicationContext` coalesces to the latest value, so doing it
    /// per-tick is cheap.
    ///
    /// A Watch that is asleep / backgrounded / circuit-broken can't take
    /// `sendMessage`, so it gets the context write alone. A foreground Watch
    /// gets immediate realtime delivery; `sendMessage`'s completion runs on an
    /// arbitrary thread, so the fallback hops back to `wcQueue` to stay off
    /// main.
    ///
    /// The context is written once per tick, whichever reason applies, and
    /// only while the tick is still the newest snapshot (`updateLiveStateContextIfLatest`).
    nonisolated func transportLiveStatePayload(_ payload: [String: any Sendable]) {
        guard let session else { return }
        // Cache the latest snapshot regardless of transport
        // outcome so a Watch that relaunches mid-workout can pull it on
        // demand via `requestCurrentState`. Cheap; overwrites the previous.
        Self.cacheLiveState(payload)
        guard canTransport(session) else { return }
        let isRecording = (payload[MessageKey.isRecording.rawValue] as? Bool) ?? false
        let canSend = session.isReachable && !Self.isCircuitOpen
        if isRecording || !canSend {
            updateLiveStateContextIfLatest(payload)
        }
        guard canSend else { return }
        sendLiveStateMessage(payload, on: session)
    }

    /// A failed `sendMessage` still has to leave the Watch with the latest
    /// state, so fall back to the application-context channel.
    ///
    /// `self` is bound once at the boundary rather than read twice through a
    /// weak reference (`self?.wcQueue.async { self?.… }`): two reads can
    /// disagree, scheduling the hop off a live `self` and then doing nothing
    /// because the second read came back nil. Binding once means the
    /// fallback either runs whole or never starts.
    nonisolated func fallBackToContext(_ payload: [String: any Sendable], after error: Error) {
        Self.logSendFailure(error)
        wcQueue.async { self.updateLiveStateContextIfLatest(payload) }
    }

    /// Writes `payload` to the application context unless a newer snapshot
    /// has been cached since (`cacheLiveState` keeps the newest by `ts`). A
    /// send error can arrive seconds after its tick; written then, a
    /// recording tick replaced the stop `stopWatchWorkoutSession` had already
    /// written, and a Watch relaunched while the phone was unreachable
    /// restored a workout that had ended.
    nonisolated private func updateLiveStateContextIfLatest(_ payload: [String: any Sendable]) {
        if let ts = payload["ts"] as? Double, let newest = Self.cachedLiveState()?["ts"] as? Double, newest > ts {
            return
        }
        updateLiveStateContextLocked(payload)
    }

    /// The OS-level WCSession emits
    /// "WCSession counterpart app not installed" + the companion
    /// `_block_invoke failed due to WCErrorCodeWatchAppNotInstalled` warning
    /// every time we try sendMessage / updateApplicationContext when the user
    /// has a paired Watch but no Watch app installed. We can't
    /// suppress those os_log lines from inside our process — but we CAN avoid
    /// issuing the call at all by checking `isWatchAppInstalled` first. That
    /// is the property WatchConnectivity itself checks before raising the
    /// error; gating on it cuts the noise to zero in that configuration.
    ///
    /// An unpaired Watch is silent too, so we don't spam logs on every tick.
    /// A session that is not activated (Watch connectivity off in Settings
    /// leaves it so for the whole process) is logged once per state, through
    /// the same once-per-message gate as the context errors.
    nonisolated private func canTransport(_ session: WCSession) -> Bool {
        guard session.activationState == .activated else {
            let message = "skipping sendLiveState — session state=\(session.activationState.rawValue)"
            if Self.noteContextError(message) { debugLog("[WatchBridge] \(message)", level: .warning) }
            return false
        }
        return session.isPaired && session.isWatchAppInstalled
    }

    /// A paired Watch with Emuqu installed, on an activated session: what the
    /// iPhone needs before it opens the Watch app for a workout
    /// (`WatchWorkoutLaunch`). Unlike `canTransport`, it logs nothing.
    nonisolated var isWatchAppReady: Bool {
        guard let session, session.activationState == .activated else { return false }
        return session.isPaired && session.isWatchAppInstalled
    }

    /// Codes from WCError.h: 7007 = `WCErrorCodeNotReachable` (expected if
    /// the Watch app isn't foreground). 7003 = `WCErrorCodeSessionMissingDelegate`.
    /// 7012 = `WCErrorCodeMessageReplyTimedOut` (Watch claims reachable but
    /// the framework gives up). Every case falls back to
    /// `updateApplicationContext` so the latest snapshot still lands when the
    /// Watch wakes up; a timeout also trips the circuit breaker so we don't
    /// spam more sends into the void.
    nonisolated private static func logSendFailure(_ error: Error) {
        let nsError = error as NSError
        guard (error as? WCError)?.code == .messageReplyTimedOut else {
            #if DEBUG
                debugLog("[WatchBridge] sendMessage error \(nsError.code): \(error.localizedDescription) — falling back to applicationContext", level: .warning)
            #endif
            return
        }
        let newCount = bumpTimeoutCount()
        #if DEBUG
            debugLog("[WatchBridge] sendMessage timed out (consecutive=\(newCount)) — falling back to applicationContext", level: .warning)
        #else
            _ = newCount
        #endif
    }

    /// `updateApplicationContext` is thread-safe, but we funnel through
    /// `wcQueue` for consistency with the rest of the transport path.
    ///
    /// When the user has no Watch app installed,
    /// every per-second sample tries to push context and every push fails
    /// with "Watch app is not installed"; logging each failure once
    /// produced ~2000 identical lines in a 35-min walk —
    /// drowning the rest of the diagnostics. We log the FIRST
    /// occurrence + every transition, but suppress the steady-state
    /// repeat. The condition is sticky (per-process); a watchOS
    /// install changes the WatchBridge isCompanionAppInstalled signal
    /// and we'd resume normal logging at that point.
    nonisolated func updateLiveStateContextLocked(_ payload: [String: any Sendable]) {
        guard let session else { return }
        // Same guard as transportLiveStatePayload.
        // Some callers reach this path directly (the `sendMessage`
        // failure fallback, `fallBackToContext`) so the guard has to be
        // local too.
        guard session.isPaired, session.isWatchAppInstalled else { return }
        do {
            try session.updateApplicationContext(payload)
            Self.lastContextErrorMessage.withLock { $0 = nil }
        } catch {
            let message = error.localizedDescription
            let shouldLog = Self.noteContextError(message)
            if shouldLog {
                debugLog("[WatchBridge] updateApplicationContext error: \(message)", level: .warning)
            }
        }
    }

    /// Sticky last-error storage so the steady-state "Watch app is not
    /// installed" failure logs once instead of per-tick. Process-local;
    /// resets on app launch.
    nonisolated private static let lastContextErrorMessage = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// Records the latest context error; true when it differs from the last
    /// one, so a repeating failure logs once instead of every push.
    nonisolated private static func noteContextError(_ message: String) -> Bool {
        lastContextErrorMessage.withLock { last in
            defer { last = message }
            return last != message
        }
    }
}
