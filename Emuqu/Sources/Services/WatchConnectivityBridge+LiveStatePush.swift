// What the Watch is shown: one live tick of workout state flattened to its wire
// dictionary, the phone's strap state, and the last snapshot kept for the Watch's
// request for the current state.

import Combine
import Foundation
import os
import WatchConnectivity

@MainActor
extension WatchConnectivityBridge {
    /// One tick of live workout state, as the Watch face needs it.
    ///
    /// A parameter object rather than a long argument list: there is exactly
    /// one caller — `WorkoutTicker+Tick.pushLiveStateToWatch` — and the
    /// arguments group naturally (`LiveTotals` carries the running totals).
    struct LiveState {
        let sport: Sport
        let heartRate: Int?
        let peakHR: Int
        let userMaxHR: Int
        let totals: LiveTotals
        let paceDisplay: String?
        let alpha1: Double?
        /// `band` in the app language, for Watch builds that read no
        /// `bandCode`.
        let band: String
        let cadenceSpm: Double?
        let targetZone: Int?
        let unitsPreference: String
        let isRecording: Bool
        let isPaused: Bool
        let autoPaused: Bool
        /// The pace `paceDisplay` shows, as a number; nil when not measured.
        var paceSecPerKm: Double?
        /// The analyzer's status for `alpha1`.
        var alpha1Status: LiveDFAAnalyzer.Status = .warmup(fractionReady: 0)

        /// The band `band` names. `LiveDFAAnalyzer` sets its `currentBand`
        /// to `Band.display(alpha1:)` whenever it sets `currentAlpha1`, and
        /// to `.unknown` whenever it clears it, so the band follows from
        /// `alpha1` alone.
        var bandCode: LiveDFAAnalyzer.Band {
            alpha1.map(LiveDFAAnalyzer.Band.display(alpha1:)) ?? .unknown
        }
    }

    /// Broadcast a live state snapshot to the Watch.
    ///
    /// Transport strategy (in order of priority):
    ///   1. If the paired Watch app is in the foreground (`isReachable`),
    ///      use `sendMessage` — immediate, realtime delivery, not throttled.
    ///      This is what keeps the live HR / DFA / distance visibly ticking.
    ///   2. Fall back to `updateApplicationContext` so the Watch gets the
    ///      most recent snapshot when it next comes to foreground.
    ///
    /// **Threading.** The main-actor caller only does cheap payload
    /// construction; everything that can block — WCSession state checks
    /// and the `sendMessage` / `updateApplicationContext` calls — hops to
    /// `wcQueue`. The workout live screen freezing at 20 min and jumping
    /// forward when the user tapped something was the main-thread
    /// fingerprint of a synchronous WC send; this removes that risk.
    ///
    /// Errors are LOGGED (not swallowed) so failures are debuggable.
    ///
    /// The payload is frozen into a `let` before it crosses the
    /// queue boundary. Every mutation happens on this thread and none after,
    /// so there is no race; but a `var` captured by an escaping closure
    /// means the next person to add a key creates one silently, and the
    /// compiler cannot prove otherwise.
    func sendLiveState(_ state: LiveState) {
        if state.isRecording, liveWorkoutStartedAt == nil {
            liveWorkoutStartedAt = Date().addingTimeInterval(-TimeInterval(state.totals.elapsedSec))
        }
        let frozen = Self.liveStatePayload(state)
        wcQueue.async { [weak self] in
            self?.transportLiveStatePayload(frozen)
        }
    }

    /// Flatten one tick into the wire dictionary. Optional metrics with no
    /// value are left out: WatchConnectivity carries property lists, which
    /// have no null. The Watch reads a metric missing from a `liveState` tick
    /// as "not measured" and clears it, so a dropped strap shows "—" rather
    /// than its last value, and zero still means zero.
    static func liveStatePayload(_ state: LiveState) -> [String: any Sendable] {
        var payload = liveStateBase(
            sport: state.sport, peakHR: state.peakHR, userMaxHR: state.userMaxHR,
            totals: state.totals, band: state.band, unitsPreference: state.unitsPreference
        )
        payload[MessageKey.isRecording.rawValue] = state.isRecording
        payload["ts"] = Date().timeIntervalSince1970
        payload[MessageKey.isPaused.rawValue] = state.isPaused
        payload[MessageKey.autoPaused.rawValue] = state.autoPaused
        addHeartRate(state.heartRate, userMaxHR: state.userMaxHR, to: &payload)
        payload[MessageKey.bandCode.rawValue] = state.bandCode.rawValue
        payload[MessageKey.alpha1Status.rawValue] = state.alpha1Status.code
        if let alpha1 = state.alpha1 { payload[MessageKey.alpha1.rawValue] = alpha1 }
        if let paceDisplay = state.paceDisplay { payload[MessageKey.paceDisplay.rawValue] = paceDisplay }
        if let pace = state.paceSecPerKm { payload[MessageKey.paceSecPerKm.rawValue] = pace }
        if let cadenceSpm = state.cadenceSpm { payload[MessageKey.cadenceSpm.rawValue] = cadenceSpm }
        if let targetZone = state.targetZone { payload[MessageKey.targetZone.rawValue] = targetZone }
        return payload
    }

    /// The running totals one live tick reports.
    struct LiveTotals {
        let elapsedSec: Int
        let distanceMeters: Double
        let elevationGainMeters: Double
    }

    /// The keys every live tick carries.
    ///
    /// The watch behavior mode goes out every tick so the Watch
    /// UI can hide its strap-pairing surface and any "tap to start"
    /// affordances when the phone owns the BLE.
    private static func liveStateBase(
        sport: Sport,
        peakHR: Int,
        userMaxHR: Int,
        totals: LiveTotals,
        band: String,
        unitsPreference: String
    ) -> [String: any Sendable] {
        [
            MessageKey.type.rawValue: MessageType.liveState.rawValue,
            MessageKey.sport.rawValue: sport.rawValue,
            MessageKey.peakHR.rawValue: peakHR,
            MessageKey.userMaxHR.rawValue: userMaxHR,
            MessageKey.elapsedSec.rawValue: totals.elapsedSec,
            MessageKey.distanceMeters.rawValue: totals.distanceMeters,
            MessageKey.elevationGainMeters.rawValue: totals.elevationGainMeters,
            MessageKey.band.rawValue: band,
            MessageKey.units.rawValue: unitsPreference,
            MessageKey.displayOnlyMode.rawValue: WatchConnectivityBridge.watchDisplayOnlyMode()
        ]
    }

    /// HR-as-%-of-max is pre-computed on the iPhone so the Watch doesn't have
    /// to know about the user-max rules (override vs the 208 − 0.7 × age fallback) —
    /// those live on the settings side.
    private static func addHeartRate(_ heartRate: Int?, userMaxHR: Int, to payload: inout [String: any Sendable]) {
        guard let heartRate else { return }
        payload[MessageKey.heartRate.rawValue] = heartRate
        guard userMaxHR > 0 else { return }
        payload[MessageKey.hrPercentOfMax.rawValue] = Int((Double(heartRate) / Double(userMaxHR) * 100).rounded())
    }

    // MARK: - Strap state (independent of workout pipeline)
    //
    // Separate channel for "is your Polar strap connected?
    // what's the battery? what's the device name?" so the Watch UI can
    // show strap readiness BEFORE a workout starts. The live-state push
    // above only runs while a workout is recording — without this
    // channel the Watch had no way to display strap status during the
    // pre-workout planning step.

    /// Mirrors the phone's strap to the Watch: once now, again on every
    /// change of connection, device or battery, and whenever the Watch asks
    /// or the session activates. Without it the Watch never hears about the
    /// phone's strap and its pre-workout hint always says none is connected.
    ///
    /// Installed once per process, from whichever of `WatchWorkoutControl`
    /// and the root view's launch work reaches it first; later calls do
    /// nothing, so one change is never pushed twice.
    func mirrorStrapState(from polar: PolarManager) {
        guard !strapMirrorInstalled else { return }
        strapMirrorInstalled = true
        onRequestStrapStateFromWatch = { [weak self, weak polar] in
            guard let polar else { return }
            self?.pushStrapState(of: polar)
        }
        onWCSessionActivated = onRequestStrapStateFromWatch
        ObservationLoop.observe(
            polar,
            initial: true,
            read: { StrapSnapshot(polar: $0) },
            onChange: { [weak self] _, snapshot in self?.pushStrapState(snapshot) }
        )
    }

    /// What the Watch is told about the phone's strap.
    private struct StrapSnapshot {
        let connected: Bool
        let deviceName: String?
        let batteryPercent: Int?

        @MainActor
        init(polar: PolarManager) {
            connected = polar.linkState.connectionState == .connected
            deviceName = connected ? polar.linkState.connectedDeviceType?.displayName : nil
            batteryPercent = connected ? polar.linkState.batteryLevel : nil
        }
    }

    private func pushStrapState(of polar: PolarManager) {
        pushStrapState(StrapSnapshot(polar: polar))
    }

    private func pushStrapState(_ snapshot: StrapSnapshot) {
        pushStrapState(connected: snapshot.connected, deviceName: snapshot.deviceName, batteryPercent: snapshot.batteryPercent)
    }

    /// Push the current Polar strap state to the Watch. Cheap to call
    /// repeatedly. Goes out by `sendMessage` when the Watch is reachable and
    /// by `transferUserInfo`, which the framework queues and delivers when
    /// the Watch wakes.
    ///
    /// It deliberately stays off the live-state path: that path caches the
    /// payload as the workout snapshot and writes it to the application
    /// context, so a strap update mid-workout would replace the snapshot a
    /// relaunched Watch restores from.
    func pushStrapState(connected: Bool, deviceName: String?, batteryPercent: Int?) {
        sendDualChannel(Self.strapStatePayload(connected: connected, deviceName: deviceName, batteryPercent: batteryPercent), label: "strapState")
    }

    /// The wire dictionary of one strap-state push.
    static func strapStatePayload(connected: Bool, deviceName: String?, batteryPercent: Int?) -> [String: any Sendable] {
        var payload: [String: any Sendable] = [
            MessageKey.type.rawValue: MessageType.strapState.rawValue,
            MessageKey.strapConnected.rawValue: connected,
            MessageKey.displayOnlyMode.rawValue: WatchConnectivityBridge.watchDisplayOnlyMode()
        ]
        if let deviceName { payload[MessageKey.strapDeviceName.rawValue] = deviceName }
        if let batteryPercent { payload[MessageKey.strapBatteryPct.rawValue] = batteryPercent }
        return payload
    }

    /// The most recent live-state snapshot pushed to the Watch,
    /// cached so we can answer the Watch's `requestCurrentState` immediately
    /// (relaunch-mid-workout restoration) without waiting for the next tick.
    /// Process-local; nil until the first live-state push of a workout.
    ///
    /// The outbound payload chain is typed `[String: any Sendable]`, which is
    /// Sendable, so the lock owns the state directly instead of a
    /// `nonisolated(unsafe) var` behind an `NSLock`: there is no mutable
    /// static for anything to reach around.
    nonisolated private static let liveStateCache =
        OSAllocatedUnfairLock<[String: any Sendable]?>(initialState: nil)

    /// An older snapshot never replaces a newer one. The stop is cached on
    /// the main thread while a live tick queued just before it is still
    /// waiting on the WatchConnectivity queue; written after, it put the
    /// cache back to "recording", and a Watch relaunched then showed a
    /// workout that had ended.
    nonisolated static func cacheLiveState(_ payload: [String: any Sendable]) {
        liveStateCache.withLock { cached in
            if let newTs = payload["ts"] as? Double, let cachedTs = cached?["ts"] as? Double, newTs < cachedTs {
                return
            }
            cached = payload
        }
    }

    nonisolated static func cachedLiveState() -> [String: any Sendable]? {
        liveStateCache.withLock { $0 }
    }
}
