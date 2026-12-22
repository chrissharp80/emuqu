// Which heart-rate source a workout records from, refusing a stale stream of
// its own, the start provenance, and starting the Polar stream or deferring it.

import CoreMotion
import Foundation
import UIKit

extension WorkoutSessionLifecycle {
    /// Which heart-rate source drives this workout.
    ///
    /// **Strap** (Polar H10 / Verity Sense): beat-to-beat RR intervals. Enables
    ///   every HRV-grade metric (RMSSD, SDNN, pNN50, DFA α1, LF/HF, Pa:Hr
    ///   decoupling at precision). This is the *canonical* source and the
    ///   default when a strap is connected.
    ///
    /// **Apple Watch**: 1 Hz wrist HR via HKWorkoutSession. Apple Watch
    ///   Series 4+ optical HR is clinically validated for workout HR within
    ///   ±5 bpm under good skin contact. Gets you HR, zones, calories,
    ///   workout log, HRR — **but not HRV**, because there's no RR stream.
    ///   If the user picks this and asks for DFA α1 later, the app shows
    ///   "not available — requires chest strap."
    ///
    /// **None**: track-only (time, distance, GPS, cadence, steps). No HR
    ///   data. Useful for quick walks where the user hasn't put a strap on
    ///   and doesn't care about HR.
    enum HRSource: String, Equatable {
        case strap
        case watch
        case none
    }

    /// start() — source-conditional pre-flight + strap downgrade cascade.
    ///
    /// Only the strap path checks Polar — watch / none users don't need the
    /// strap connected and shouldn't be blocked on it. Watch-only sessions
    /// capture no RR, so HRV-grade metrics (RMSSD, SDNN, DFA α1, LF/HF) won't
    /// be computed; the UI warns the user of this before `start()`.
    ///
    /// For `.strap`: if the strap dropped out between the user tapping the
    /// start button on the ready screen and this `start()` running (BLE
    /// disconnect, app backgrounded briefly, strap fell off), we downgrade
    /// rather than throw. The user expected to start a workout — failing the
    /// start with "Not connected" after they JUST saw "ready to start with
    /// strap connected" is confusing. Downgrading lets the
    /// workout proceed and the post-summary notes the missing HR source.
    func resolveEffectiveSource(requested source: HRSource) throws -> HRSource {
        guard source == .strap else { return source }
        try stopOwnStaleStreamOrRefuse()
        // The cascade itself lives in `WorkoutHRSourceResolver` — pure, and
        // tested. Everything below is the side effects it decided on.
        let resolution = currentSourceResolution(requested: source)
        WorkoutHRSourceResolver.log(resolution)
        // The source to record comes from the resolver too; nil is a busy strap.
        guard let resolved = WorkoutHRSourceResolver.provenanceSource(for: resolution) else {
            throw WorkoutRecorderError.strapBusy
        }
        if case .reconnectThenUseStrap = resolution {
            core.strapDiscovery.connectToLastDevice()
        }
        return resolved
    }

    /// Reads what is actually attached right now and asks the resolver. The
    /// live reads are here; the decision they feed is pure and tested.
    private func currentSourceResolution(requested source: HRSource) -> WorkoutHRSourceResolver.Resolution {
        WorkoutHRSourceResolver.resolve(
            requested: source,
            strapIsRecordingOnDevice: core.strapRecording.isRecordingOnDevice,
            strapIsConnected: core.strapLink.connectionState == .connected,
            hasKnownDevices: !core.strapPairings.knownDevices.isEmpty,
            isWatchPaired: services.watchConnectivityBridge.isWatchPaired
        )
    }

    /// A live Polar stream while no workout records is either this recorder's
    /// own lingering post-workout stream (the HRR capture keeps it open up to
    /// 120 s) or another session's: RRCollector's overnight and quick
    /// streaming buffer on the same manager, and a Verity Sense overnight, an
    /// overnight without the strap's internal backup, or a quick reading is
    /// not `isRecordingOnDevice`, so the resolver does not see it. Our own
    /// stream (the start stamp this recorder took) is stopped inline so the
    /// user is not bounced; this catches starts that skip the summary's
    /// `acknowledgeFinished` (the Watch's Start, or Start before the summary
    /// has rendered). Any other stream refuses the start with `strapBusy`
    /// rather than discard that session's buffered beats.
    ///
    /// So does a night the Record screen is still ending: its stream has
    /// stopped, but it has yet to stop and download the strap's recording and,
    /// on a Verity Sense, release the link. A workout started then had its
    /// backup stopped by the night's gate, its recording downloaded as the
    /// night, or its strap disconnected under it.
    private func stopOwnStaleStreamOrRefuse() throws {
        guard !core.recordScreenLifecycle.isEndingOvernight else {
            debugLog("[Recorder.start] BAIL: a night's ending still holds the strap", level: .warning)
            throw WorkoutRecorderError.strapBusy
        }
        let stream = core.strapStream
        guard stream.isStreaming else { return }
        guard stream.isBuffering(startedAt: lifecycle.ownedStrapStreamStart) else {
            debugLog("[Recorder.start] BAIL — the strap is buffering for another session", level: .warning)
            throw WorkoutRecorderError.strapBusy
        }
        debugLog("[Recorder.start] stale Polar stream detected with recorder idle — stopping inline before new session")
        _ = stream.stopStreaming()
    }

    /// start() — device-provenance construction from the post-downgrade source.
    ///
    /// Provenance reflects the chosen source so downstream analysis (and
    /// the post-summary) knows which fields are trustworthy. Use the
    /// post-downgrade `effectiveSource` so a strap-was-requested-but-
    /// disconnected workout records as `.none` and the analyzer doesn't
    /// expect HRV-grade data that was never captured.
    func makeStartProvenance(effectiveSource: HRSource) -> DeviceProvenance {
        let identity: (id: String, model: String, type: PolarDeviceType?)
        switch effectiveSource {
        case .strap:
            identity = (
                core.strapLink.connectedDeviceId ?? "unknown",
                core.strapLink.connectedDeviceType?.displayName ?? "Polar device",
                core.strapLink.connectedDeviceType
            )
        case .watch:
            identity = ("apple-watch", "Apple Watch", nil)
        case .none:
            identity = ("none", "No HR Source", nil)
        }
        return DeviceProvenance.current(
            deviceId: identity.id,
            deviceModel: identity.model,
            deviceType: identity.type,
            firmwareVersion: nil,
            recordingMode: .streaming
        )
    }

    /// start() — owns `step=polar.startStreaming`.
    ///
    /// Strap-only: start buffering the strap's beats. Watch / none don't need it.
    ///
    /// This never waits for the strap. Buffering starts whether or not the
    /// strap is linked yet — `resolveEffectiveSource` has already asked a
    /// disconnected strap to reconnect — and the link delivers beats as soon as
    /// the strap is ready. If it never comes, the tick's `HRArbitration` tells
    /// the user why there is no heart rate; the workout is never blocked.
    func beginPolarStreamingOrDefer(effectiveSource: HRSource, workoutId: UUID) throws {
        lifecycle.strapNotice = nil
        guard effectiveSource == .strap else { return }
        debugLog("[Recorder.start] step=polar.startStreaming (link: \(core.strapLink.connectionState))")
        try core.strapStream.startStreaming()
        lifecycle.ownedStrapStreamStart = core.strapStream.streamingStartTime
        debugLog("[Recorder.start] step=polar.startStreaming done")
        startDeviceInternalBackupIfPossible(workoutId: workoutId, streamStart: lifecycle.ownedStrapStreamStart)
    }
}
