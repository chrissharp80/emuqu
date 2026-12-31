import Foundation
import HealthKit
import os
import WatchConnectivity

// Runs an HKWorkoutSession on the Watch for two reasons:
//   1. Keep-alive — while the iOS phone is recording via Polar, the Watch
//      keeps a parallel session running so wrist HR is dense (1 Hz) and the
//      Watch stays awake.
//   2. HR fallback — if the phone's Polar strap disconnects (sweat, user
//      takes it off during HRR capture), the Watch's wrist HR is forwarded
//      back to the phone so HRR capture can still succeed.
//
// A workout reaches it three ways: the iPhone opening this app for the
// workout it started (`HKHealthStore.startWatchApp`, which watchOS hands to
// `WatchAppDelegate.handle(_:)`), the iPhone's live state saying it records,
// and in legacy mode the iPhone's `startWorkout` message. All three call the
// same idempotent `start`, so the Watch runs one session.
//
// The Watch session never writes a standalone HKWorkout — that would
// duplicate the canonical workout the iOS app writes. Stopping follows
// Apple's order (stop the activity; once `.stopped`, end the builder's
// collection; then end the session) and discards the builder's workout
// rather than finishing it.
@Observable
final class WatchWorkoutManager: NSObject {
    private let healthStore = HKHealthStore()
    private let log = Logger(subsystem: "com.chrissharp.flowrecovery", category: "WatchWorkout")
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    /// Sessions asked to stop, with their builders, until each reaches
    /// `.stopped` and its builder's collection has ended.
    @ObservationIgnored private var stopping: [ObjectIdentifier: StoppingSession] = [:]
    /// True once we've successfully requested HK authorization. The
    /// Watch app needs its own auth grant — iOS auth doesn't transfer.
    /// Without this, the first `HKWorkoutSession(...)` call throws and
    /// the keep-alive never starts, so the Watch app drops out mid-
    /// workout and needs a soft restart.
    @ObservationIgnored private var hasRequestedAuth = false
    /// A start is waiting on the authorization answer or on a recovery (see
    /// `finishPendingStart`); a second start (iOS sends it twice) must not
    /// begin another wait. `stop()` clears it, so a workout that ended during
    /// the wait does not start a session afterwards.
    @ObservationIgnored private var startPending = false
    /// The configuration of the pending start, applied once the wait resolves.
    @ObservationIgnored private var pendingConfiguration: HKWorkoutConfiguration?
    /// The authorization request a pending start waits on is outstanding.
    @ObservationIgnored private var authorizationInFlight = false
    /// watchOS is handing back a session that was running when the app was
    /// ended (`recoverActiveSession`); a start waits for it rather than
    /// running a second session beside it.
    @ObservationIgnored private var recoveryPending = false
    /// The running session is one the iPhone has not yet confirmed with its
    /// recording state: taken over by `recoverActiveSession`, or started by
    /// `handle(_:)` (`launchedByPhone`). A not-recording report stops it
    /// (`notePhoneNotRecording`).
    @ObservationIgnored private var sessionAwaitsPhoneRecording = false
    /// When the iPhone opened this app for the session awaiting it (seconds
    /// since 1970); a not-recording report sent before then is ignored.
    @ObservationIgnored private var launchedByPhoneAt: Double?
    /// What the iPhone last said while a recovery was outstanding: true for a
    /// start (it is recording), false for a stop or a report that it is not
    /// recording, nil for nothing yet. `finishRecovery` applies it to the
    /// session it takes over, which did not exist yet when the iPhone spoke.
    @ObservationIgnored private var phoneRecordingDuringRecovery: Bool?

    /// Most recent HKWorkoutSession start failure, shown under the live
    /// metrics so the user knows wrist-HR fallback won't fire. nil when start
    /// succeeded or hasn't been attempted. Silently swallowing the start
    /// error makes strap-drop fallback look broken when the real cause is
    /// missing HK auth.
    private(set) var lastStartError: String?

    /// The Watch ended its own session without the iPhone: the wrist End with
    /// the iPhone out of reach, or the iPhone app silent for
    /// `WatchMessageDecoding.phoneSilenceLimit`. The live screen says so
    /// instead of showing the last numbers as if the workout were still
    /// running. Cleared when a session starts again.
    private(set) var endedWithoutPhone = false

    /// When the iPhone app last sent the Watch anything; see
    /// `watchForPhoneSilence`.
    @ObservationIgnored private var lastPhoneContact = Date()
    @ObservationIgnored private var phoneSilenceTask: Task<Void, Never>?
    /// The session was ended because the iPhone app went quiet, and the
    /// iPhone has not been heard from since.
    @ObservationIgnored private var endedForPhoneSilence = false
    /// The configuration of the running (or silence-ended) session, to
    /// restart it with.
    @ObservationIgnored private var sessionConfiguration: HKWorkoutConfiguration?
    /// `followPhoneMessages` has run.
    @ObservationIgnored private var followsPhoneMessages = false

    /// Request HK authorization on Watch. Idempotent; a no-op after the
    /// first successful call. The system shows its prompt only for types
    /// not yet decided, so after the first answer this is silent.
    func requestAuthorizationIfNeeded() async {
        guard !hasRequestedAuth, HKHealthStore.isHealthDataAvailable() else { return }
        let toShare: Set<HKSampleType> = [
            HKQuantityType.workoutType()
        ]
        // Heart rate is the only type the Watch reads; the workout type is
        // shared because the live session needs it.
        let toRead: Set<HKObjectType> = [HKQuantityType(.heartRate)]
        do {
            try await healthStore.requestAuthorization(toShare: toShare, read: toRead)
            hasRequestedAuth = true
        } catch {
            // Non-fatal. The next `start()` will surface a useful error.
            await MainActor.run {
                self.lastStartError = String(localized: "Apple Health authorization failed: \(error.localizedDescription)")
            }
        }
    }

    /// A start from the iPhone's live state or its `startWorkout` message
    /// (`sportRaw` is the iPhone's `Sport` raw value). It also confirms a
    /// session the iPhone has not yet confirmed, since the iPhone records.
    func start(sportRaw: String?) {
        start(configuration: WatchMessageDecoding.workoutConfiguration(forSport: sportRaw), launchedByPhone: false)
    }

    /// Idempotent. iOS sends `startWorkout` over both `sendMessage` and
    /// `transferUserInfo`, its live state repeats `isRecording`, and it also
    /// opens this app for the workout (`handle(_:)`), so the Watch sees
    /// several starts for one workout; only the first starts a session, and
    /// a session running or pending keeps the rest from starting a second.
    ///
    /// A start from `handle(_:)` (`launchedByPhone`) has not been confirmed by
    /// the iPhone's recording state yet: until it is, a not-recording report
    /// stops it, as for a recovered session.
    func start(configuration: HKWorkoutConfiguration, launchedByPhone: Bool) {
        noteStartRequest(launchedByPhone: launchedByPhone)
        guard session == nil, !startPending else {
            log.info("[WatchWorkout] start ignored: session \(self.session == nil ? "pending" : "running")")
            return
        }
        sessionAwaitsPhoneRecording = launchedByPhone
        launchedByPhoneAt = launchedByPhone ? Date().timeIntervalSince1970 : nil
        sessionConfiguration = configuration
        endedWithoutPhone = false
        startPending = true
        pendingConfiguration = configuration
        log.info("[WatchWorkout] start activity=\(configuration.activityType.rawValue) launchedByPhone=\(launchedByPhone)")
        // Most launches already requested this from `WatchApp.onAppear`, but a
        // fresh install where the user taps Start before that settles has
        // not, and neither has a relaunch watchOS made in the background:
        // wait for the answer, or the session throws for lack of it.
        if !hasRequestedAuth, !authorizationInFlight { awaitAuthorization() }
        finishPendingStart()
    }

    /// A start from the iPhone's state or message says the iPhone records:
    /// a session it had not confirmed is now its workout's, and a recovery
    /// still outstanding learns it.
    private func noteStartRequest(launchedByPhone: Bool) {
        guard !launchedByPhone else { return }
        sessionAwaitsPhoneRecording = false
        launchedByPhoneAt = nil
        if recoveryPending { phoneRecordingDuringRecovery = true }
    }

    private func awaitAuthorization() {
        authorizationInFlight = true
        Task {
            await requestAuthorizationIfNeeded()
            authorizationInFlight = false
            finishPendingStart()
        }
    }

    /// Starts the session a start is holding, once nothing it waits on is
    /// outstanding (the authorization answer, a recovery, a session still
    /// stopping: watchOS runs one workout session per app), unless `stop()`
    /// cancelled it in the meantime. A recovered session already running is
    /// kept, not joined by a second one.
    private func finishPendingStart() {
        guard startPending, !authorizationInFlight, !recoveryPending, stopping.isEmpty else { return }
        startPending = false
        if session == nil { startWorkoutSession(configuration: pendingConfiguration) }
    }

    // MARK: - Recovery after a relaunch

    /// watchOS ended the app while its workout session ran (a crash, memory
    /// pressure) and relaunched it to hand the session back
    /// (`WatchAppDelegate.handleActiveWorkoutRecovery`). The session is taken
    /// over, so the start the iPhone's state then asks for keeps it instead of
    /// running a second one beside it. If the iPhone reports it is not
    /// recording, the session is stopped like any other, also when the report
    /// arrives before watchOS has handed the session back.
    ///
    /// `@Sendable`: HealthKit calls back on its own queue.
    func recoverActiveSession() {
        recoveryPending = true
        phoneRecordingDuringRecovery = nil
        healthStore.recoverActiveWorkoutSession { @Sendable recovered, _ in
            // An error means there was no session to hand back; a pending
            // start then runs a new one.
            Task { @MainActor in self.finishRecovery(recovered) }
        }
    }

    /// A session that started while the recovery was outstanding (none
    /// should: a start waits for it) keeps running, and the recovered one is
    /// stopped rather than left beside it. What the iPhone said during the wait
    /// (`phoneRecordingDuringRecovery`) then applies to the session taken
    /// over: after a start it is the iPhone's workout's session, and after a
    /// stop or a not-recording report it is stopped at once.
    private func finishRecovery(_ recovered: HKWorkoutSession?) {
        recoveryPending = false
        let phoneRecording = phoneRecordingDuringRecovery
        phoneRecordingDuringRecovery = nil
        if let recovered, session == nil {
            adopt(recovered, askedForByPhone: phoneRecording == true)
            if phoneRecording == false { stop() }
        } else if let recovered {
            beginStopping(recovered, builder: recovered.associatedWorkoutBuilder())
        }
        finishPendingStart()
    }

    private func adopt(_ recovered: HKWorkoutSession, askedForByPhone: Bool) {
        let recoveredBuilder = recovered.associatedWorkoutBuilder()
        recovered.delegate = self
        recoveredBuilder.delegate = self
        session = recovered
        builder = recoveredBuilder
        sessionAwaitsPhoneRecording = !askedForByPhone
        watchForPhoneSilence()
    }

    /// The iPhone reports it is not recording, and was not before either (a
    /// stop it reports goes to `stop()`). A session the iPhone never
    /// confirmed (recovered, or started by `handle(_:)` for a start that then
    /// failed on the iPhone) is stopped, rather than holding the sensor until
    /// the phone-silence check ends it; a session started for the iPhone's
    /// workout is left to the iPhone's stop. While watchOS has not yet
    /// handed the session back, the report is kept for `finishRecovery`. A
    /// report sent before the iPhone opened this app for its workout
    /// (`sentAt`, seconds since 1970) is older than that start and ignored.
    func notePhoneNotRecording(sentAt: Double?) {
        if recoveryPending { phoneRecordingDuringRecovery = false }
        guard sessionAwaitsPhoneRecording,
              !WatchMessageDecoding.predatesPhoneLaunch(sentAt: sentAt, launchedAt: launchedByPhoneAt) else { return }
        log.info("[WatchWorkout] iPhone not recording: stopping the unconfirmed session")
        stop()
    }

    private func startWorkoutSession(configuration: HKWorkoutConfiguration?) {
        do {
            try beginSession(with: configuration ?? WatchMessageDecoding.workoutConfiguration(forSport: nil))
            lastStartError = nil
        } catch {
            noteStartFailure(error)
        }
    }

    private func beginSession(with config: HKWorkoutConfiguration) throws {
        let started = try HKWorkoutSession(healthStore: healthStore, configuration: config)
        let workoutBuilder = started.associatedWorkoutBuilder()
        workoutBuilder.dataSource = HKLiveWorkoutDataSource(
            healthStore: healthStore, workoutConfiguration: config
        )
        started.delegate = self
        workoutBuilder.delegate = self
        session = started
        builder = workoutBuilder
        started.startActivity(with: Date())
        // `@Sendable`: HealthKit calls this on its own queue, and a closure
        // formed in this main-actor type would otherwise assert main there.
        let attempt = ObjectIdentifier(started)
        workoutBuilder.beginCollection(withStart: Date()) { @Sendable collecting, error in
            guard !collecting, let error else { return }
            Task { @MainActor in self.noteStartFailure(error, of: attempt) }
        }
        watchForPhoneSilence()
    }

    /// Not fatal — the phone stays authoritative for the canonical recording —
    /// but the user needs to know wrist-HR fallback will not fire for this
    /// session, or a strap drop leaves a dead HR display with no explanation.
    ///
    /// `attempt` is the session the failed start made (nil when none was
    /// made). HealthKit reports a failed collection later, so the message is
    /// shown only while that session is still the current one: a report for
    /// a session already stopped, or replaced by a new start, says nothing
    /// about the workout on the wrist now.
    private func noteStartFailure(_ error: Error, of attempt: ObjectIdentifier? = nil) {
        let message = String(localized: "Wrist HR fallback not started: \(error.localizedDescription). Open Emuqu on your iPhone to verify Apple Health permissions.")
        Task { @MainActor in
            guard Self.failureIsCurrent(attempt, current: self.session.map(ObjectIdentifier.init)) else { return }
            self.lastStartError = message
        }
    }

    /// Whether a start failure belongs to the session now running: one with
    /// no session of its own (the start threw) always does.
    nonisolated static func failureIsCurrent(_ attempt: ObjectIdentifier?, current: ObjectIdentifier?) -> Bool {
        guard let attempt else { return true }
        return attempt == current
    }

    /// Idempotent. iOS sends stopWorkout via dual-channel (sendMessage +
    /// transferUserInfo) so the Watch may see it twice; the references are
    /// cleared first, so the second call finds no session and stops nothing
    /// twice. The session's activity stops here; the rest of the teardown
    /// runs when it reports `.stopped` (`finishStopped`).
    func stop() {
        startPending = false
        endedForPhoneSilence = false
        sessionAwaitsPhoneRecording = false
        launchedByPhoneAt = nil
        if recoveryPending { phoneRecordingDuringRecovery = false }
        phoneSilenceTask?.cancel()
        phoneSilenceTask = nil
        guard let session, let builder else { return }
        self.session = nil
        self.builder = nil
        beginStopping(session, builder: builder)
    }

    /// Stops `session`'s activity, keeping its builder until the session
    /// reports `.stopped`, when its collection ends (Apple's order: stop the
    /// activity, then end the collection, then end the session).
    /// A recovered session not taken over gets its delegate here, so its
    /// `.stopped` report reaches `finishStopped` too. A session whose
    /// activity is not running or paused (it has not reported running yet)
    /// will never report `.stopped`, so it is discarded and ended at once.
    private func beginStopping(_ session: HKWorkoutSession, builder: HKLiveWorkoutBuilder) {
        guard session.state == .running || session.state == .paused else {
            log.info("[WatchWorkout] ending a session that was not running (state \(session.state.rawValue))")
            builder.discardWorkout()
            session.end()
            return
        }
        session.delegate = self
        stopping[ObjectIdentifier(session)] = StoppingSession(session: session, builder: builder)
        log.info("[WatchWorkout] stopping session")
        session.stopActivity(with: Date())
    }

    // MARK: - Ending without the iPhone

    /// The wrist Stop. The iPhone stays the one that ends and saves the
    /// workout, so the Watch's own session normally ends when the iPhone
    /// reports it stopped. With the iPhone unreachable that report may never
    /// come — the iPhone app may have been closed or crashed — so the Watch
    /// ends its session here and stops the heart-rate sensor, while the stop
    /// request stays queued for the iPhone.
    func noteWristStop(phoneReachable: Bool) {
        guard WatchMessageDecoding.endsSessionOnWristStop(phoneReachable: phoneReachable) else { return }
        stop()
        endedWithoutPhone = true
    }

    /// Follows every message `sessionManager` applies from the iPhone app for
    /// the life of the app; each one is phone contact. Called after the
    /// session manager has applied it, so `phoneRecording` is the iPhone's
    /// state in that message. Safe to call repeatedly; only the first sticks.
    func followPhoneMessages(of sessionManager: WatchSessionManager) {
        guard !followsPhoneMessages else { return }
        followsPhoneMessages = true
        sessionManager.onPhoneMessageApplied = { [weak self] phoneRecording in
            self?.notePhoneContact(phoneRecording: phoneRecording)
        }
    }

    /// Called for every message from the iPhone app. A session the Watch
    /// ended for silence starts again when the iPhone is back and still
    /// recording, so the rest of the workout keeps its keep-alive.
    func notePhoneContact(phoneRecording: Bool) {
        lastPhoneContact = Date()
        guard endedForPhoneSilence else { return }
        endedForPhoneSilence = false
        guard phoneRecording else { return }
        start(configuration: sessionConfiguration ?? WatchMessageDecoding.workoutConfiguration(forSport: nil), launchedByPhone: false)
    }

    /// While the session runs, checks once a minute whether the iPhone app
    /// has gone quiet for longer than `WatchMessageDecoding.phoneSilenceLimit`
    /// and, if so, ends the session: a recording iPhone sends its state every
    /// second, so that long without a word means the iPhone app is gone, and
    /// the session would otherwise hold the heart-rate sensor and the workout
    /// indicator until the iPhone app next opened.
    private func watchForPhoneSilence() {
        phoneSilenceTask?.cancel()
        lastPhoneContact = Date()
        phoneSilenceTask = Task { [weak self] in
            await self?.checkForPhoneSilence()
        }
    }

    /// Returns once the session has ended, or when cancelled because it
    /// ended or restarted elsewhere.
    private func checkForPhoneSilence() async {
        do {
            repeat {
                try await Task.sleep(for: WatchMessageDecoding.phoneSilenceCheckInterval)
            } while !endIfPhoneSilent()
        } catch {
            // swallow-ok: Task.sleep throws only CancellationError; stop() cancelled the check
            return
        }
    }

    /// True when it ended the session (or there is none left to watch).
    private func endIfPhoneSilent() -> Bool {
        guard session != nil else { return true }
        guard WatchMessageDecoding.phoneSilenceExceeded(lastContact: lastPhoneContact, now: Date()) else { return false }
        stop()
        endedForPhoneSilence = true
        endedWithoutPhone = true
        return true
    }

    private func forwardLatestHR(_ bpm: Int) {
        guard WCSession.default.isReachable else { return }
        WCSession.default.sendMessage([
            "type": "watchHRSample",
            "heartRate": bpm
        ], replyHandler: nil)
    }
}

/// A session asked to stop, and the builder whose collection ends once the
/// session reports `.stopped`.
struct StoppingSession {
    let session: HKWorkoutSession
    let builder: HKLiveWorkoutBuilder
}

extension WatchWorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in self.sessionChanged(workoutSession, to: toState, at: date) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.log.error("[WatchWorkout] session failed: \(error.localizedDescription)")
            self.release(workoutSession)
        }
    }

    /// `.stopped`, whether asked for here or by watchOS (another workout app
    /// took over, say): the builder's collection ends, its workout is
    /// discarded (the iPhone owns the saved one) and the session is ended,
    /// in the order Apple gives. `.ended`: nothing is left to do.
    private func sessionChanged(_ workoutSession: HKWorkoutSession, to state: HKWorkoutSessionState, at date: Date) {
        switch state {
        case .stopped: finishStopped(workoutSession, at: date)
        case .ended: release(workoutSession)
        default: break
        }
    }

    private func finishStopped(_ workoutSession: HKWorkoutSession, at date: Date) {
        let id = ObjectIdentifier(workoutSession)
        if stopping[id] == nil, session === workoutSession, let builder {
            stopping[id] = StoppingSession(session: workoutSession, builder: builder)
        }
        forgetIfCurrent(workoutSession)
        guard let entry = stopping[id] else {
            workoutSession.end()
            return
        }
        // `@Sendable`: HealthKit calls this on its own queue.
        entry.builder.endCollection(withEnd: date) { @Sendable _, error in
            Task { @MainActor in self.endStopped(id, collectionError: error) }
        }
    }

    private func endStopped(_ id: ObjectIdentifier, collectionError: Error?) {
        guard let entry = stopping.removeValue(forKey: id) else { return }
        if let collectionError {
            log.error("[WatchWorkout] endCollection failed: \(collectionError.localizedDescription)")
        }
        entry.builder.discardWorkout()
        entry.session.end()
        log.info("[WatchWorkout] session stopped, collection ended, workout discarded, session ended")
        finishPendingStart()
    }

    private func release(_ workoutSession: HKWorkoutSession) {
        stopping[ObjectIdentifier(workoutSession)] = nil
        forgetIfCurrent(workoutSession)
        finishPendingStart()
    }

    /// A session watchOS ended, stopped or failed is let go: held on to, it
    /// made every later `start()` return early, so no keep-alive and no
    /// wrist-HR fallback until the Watch app was relaunched.
    private func forgetIfCurrent(_ workoutSession: HKWorkoutSession) {
        guard session === workoutSession else { return }
        session = nil
        builder = nil
    }
}

extension WatchWorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        guard collectedTypes.contains(hrType) else { return }
        let stats = workoutBuilder.statistics(for: hrType)
        // Type-safe unit construction. A string form like
        // `HKUnit(from: "count/min")` would crash silently if the string
        // ever drifted; the canonical typed form can't.
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        if let quantity = stats?.mostRecentQuantity()?.doubleValue(for: bpmUnit) {
            let bpm = Int(quantity.rounded())
            Task { @MainActor in self.forwardLatestHR(bpm) }
        }
    }
}
