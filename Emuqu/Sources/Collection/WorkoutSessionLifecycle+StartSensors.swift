// The sensors a start brings up besides the strap: Zwift broadcast, location,
// motion access, the pedometer, and secondary sensors such as the foot pod.

import CoreMotion
import Foundation
import UIKit

extension WorkoutSessionLifecycle {
    /// Advertise heart rate and power to trainer apps when this device
    /// accepted the disclosure and the setting is on. Per-tick updates are
    /// pushed from `incrementalBackupTick`; here the advertisement starts so
    /// trainer apps can pair the moment the workout begins. Called inline:
    /// the peripheral manager was built before the tap (`prepareStart`), and
    /// a manager whose radio is not yet powered on keeps the request and
    /// advertises on `.poweredOn`.
    ///
    /// The setting alone is not enough: it comes back from the iCloud settings
    /// backup on a new device, where the disclosure was never shown. Only a
    /// device that accepted it (`BroadcasterDisclosure`) broadcasts.
    func startZwiftBroadcastIfAllowed() {
        guard BroadcasterDisclosure.allowsBroadcast(settingEnabled: settingsProvider().enableZwiftBroadcast) else { return }
        services.zwiftPeripheralBroadcaster.startBroadcasting()
    }

    /// GPS starts with the workout, inline. The stack was built before the
    /// tap (`WorkoutRecorder.prepareStart`), so starting it only starts
    /// updates, which "returns immediately" (Apple, `startUpdatingLocation`).
    /// A start that reaches here without it built builds it now, on this
    /// path, and says so.
    func startLocationTracking(sport: Sport) {
        guard sport.usesGPS else { return }
        if sensors.startedLocation == nil {
            debugLog("[Recorder.start] location stack built on the start path — prepareStart(for:) was not called", level: .warning)
        }
        sensors.location.startTracking()
    }

    /// Holds the one-off query below until CoreMotion answers it.
    private static let motionAccessProbe = CMPedometer()

    /// Ask for Motion & Fitness access when the workout starts, so iOS shows
    /// its prompt on the recording screen rather than later (otherwise it
    /// first appears over the Workout Summary). An empty pedometer query is what
    /// raises the prompt: CoreMotion has no explicit request call. Only for
    /// sports that use motion data — the pedometer sports and GPS sports,
    /// whose elevation comes from the barometer — and only while the answer
    /// is still undetermined. Called inline: the query answers through its
    /// handler on a serial queue (`CMPedometer.h`), so it cannot hold up the
    /// start.
    func requestMotionAccessIfUndetermined(sport: Sport) {
        guard Self.pedometerSports.contains(sport) || sport.usesGPS,
              CMPedometer.authorizationStatus() == .notDetermined,
              CMPedometer.isStepCountingAvailable() else { return }
        let now = Date()
        Self.motionAccessProbe.queryPedometerData(from: now, to: now) { @Sendable _, _ in }
    }

    /// Sports whose distance and cadence come from the pedometer.
    static let pedometerSports: Set<Sport> = [.walk, .run, .trailRun, .hike, .treadmill]

    /// Pedometer runs for every motion-based sport. CMPedometer works
    /// indoors (no GPS) and is the source of truth for walk/run distance
    /// when GPS is unavailable or unreliable. Called inline: `startUpdates`
    /// delivers its results on a serial queue (`CMPedometer.h`).
    func startPedometer(sport: Sport) {
        guard Self.pedometerSports.contains(sport) else { return }
        sensors.pedometer.start()
    }

    /// Auto-reconnect previously-paired secondary sensors at workout start.
    /// Without this, the foot pod / FTMS bike trainer / PM5 rower stay
    /// disconnected even when the user paired them previously — they'd have to
    /// dig through Settings every time. Fire-and-forget per device: the connect
    /// callback updates the manager's published state, which feeds the live
    /// snapshot. If the device isn't in range / dead battery, the manager
    /// simply stays disconnected and the workout proceeds without it.
    ///
    /// The Bluetooth calls run one main-actor hop later, after the first
    /// frame of the recording screen; none needs to finish before `start()`
    /// returns, as each manager publishes state when its device answers. A
    /// workout stopped before the hop leaves its sensors alone.
    ///
    /// Scope: the rower, and the foot-pod manager — which is also the reader
    /// for Cycling Power (0x1818) and FTMS Indoor Bike Data (0x2AD2), so a
    /// power-capable trainer (KICKR, Tacx Neo, Zwift Hub) is kept and
    /// reconnected for `.bike` / `.indoorBike` (see `manageFootPod`).
    func reconnectOrDisconnectSecondarySensors(sport: Sport) {
        manageFootPod(for: sport, pod: services.footPodManager, stillRecording: { [weak self] in self?.isStillRecording ?? false })
        services.concept2Manager.holdLinkForWorkout(sport == .row)
        guard sport == .row,
              !services.concept2Manager.knownDevices.isEmpty,
              services.concept2Manager.connectionState == .disconnected
        else { return }
        let concept2 = services.concept2Manager
        let ledger = lifecycle
        ledger.startWork.pending.insert(.secondarySensors)
        Task { @MainActor [weak self] in
            defer { ledger.startWork.pending.remove(.secondarySensors) }
            guard self?.isStillRecording == true else { return }
            concept2.reconnectLast()
        }
    }

    /// Whether the workout this start began is still recording: a deferred
    /// start step does nothing once it has stopped.
    private var isStillRecording: Bool {
        if case .recording = lifecycle.phase { return true }
        return false
    }
}

@MainActor
/// Sport-gated: the type of exercise decides which meters and wearables to
/// look for. Waking a shoe pod over BLE for every sport is useless on bike/row, and
/// for the user it surfaces as 'why is the strap busy reconnecting some
/// sensor I'm not using?'.
///
/// The same manager reads bike trainers and power meters (Cycling Power,
/// FTMS Indoor Bike Data), so on `.bike` / `.indoorBike` a remembered
/// power-capable device is kept and reconnected: disconnecting it left an
/// indoor ride with no power, no NP/IF/power TSS, and a Zwift broadcast of
/// heart rate only. Anywhere else the linked device is DISCONNECTED so it
/// doesn't deliver stale cadence/pace into the workout context (a bike's
/// pedal cadence ≠ run cadence).
///
/// The connect or disconnect runs one main-actor hop later and only while
/// `stillRecording`: a workout stopped in between leaves the pod alone.
private func manageFootPod(for sport: Sport, pod: FootPodManager, stillRecording: @escaping @MainActor () -> Bool) {
    let usesPod = footPodManagerServes(sport, pod: pod)
    pod.holdLinkForWorkout(usesPod)
    guard usesPod else { return disconnectFootPodIfLinked(pod, stillRecording: stillRecording) }
    guard let device = footPodDeviceToReconnect(for: sport, pod: pod),
          pod.connectionState == .disconnected else { return }
    Task { @MainActor in
        guard stillRecording() else { return }
        debugLog("[FootPod] Connecting the remembered pod for the workout")
        pod.connect(deviceId: device.id)
    }
}

/// A sport that does not use the pod drops a linked one, one hop later.
@MainActor
private func disconnectFootPodIfLinked(_ pod: FootPodManager, stillRecording: @escaping @MainActor () -> Bool) {
    guard pod.connectionState == .connected else { return }
    Task { @MainActor in
        guard stillRecording() else { return }
        pod.disconnect()
    }
}

/// Foot sports (the pedometer sports) use a shoe pod; bike sports use the
/// manager only when a remembered device carries power (a trainer or power
/// meter), wherever it sits in the remembered list.
@MainActor
private func footPodManagerServes(_ sport: Sport, pod: FootPodManager) -> Bool {
    if WorkoutSessionLifecycle.pedometerSports.contains(sport) { return true }
    guard sport == .bike || sport == .indoorBike else { return false }
    return pod.knownDevices.contains { $0.supportsPower }
}

/// The remembered device a workout of this sport reconnects: the most recent
/// one for a foot sport (as `reconnectLast` picks), the most recent
/// power-carrying one for a bike sport. Nil when none is remembered.
@MainActor
private func footPodDeviceToReconnect(for sport: Sport, pod: FootPodManager) -> FootPodManager.KnownFootPod? {
    guard sport == .bike || sport == .indoorBike else { return pod.knownDevices.first }
    return pod.knownDevices.first { $0.supportsPower }
}
