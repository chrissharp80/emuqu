// The workout's metrics at finalize: distance, elevation, the analyzer's metrics,
// power aggregates with the FTP-anchored ones, active duration, the route TRIMP
// estimate and rowing telemetry.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutFinalizer {
    /// The live tick's precedence, so the saved distance is the one the user
    /// watched: the PM5's odometer owns a row; otherwise the largest of GPS,
    /// pedometer and foot pod (GPS reads zero indoors, where a treadmill's
    /// foot pod or the pedometer still measures), with the sensor that
    /// measured it (`WorkoutDistanceSource.leading`). The track runs through
    /// any pause so the map stays whole; the analyzer leaves the paused
    /// stretch out of the GPS distance, and the pedometer and foot-pod
    /// readings drop what accrued while paused. For a stop dated earlier than
    /// it arrived, the counters that ran on past it are capped at the
    /// distance shown then.
    func finalDistance(sport: Sport, computed: WorkoutMetadata) -> (meters: Double, source: WorkoutDistanceSource?) {
        let cap = recording.distanceCapMeters ?? .infinity
        if sport == .row, let ergDistance = services.concept2Manager.distanceMeters {
            return (min(ergDistance, cap), .erg)
        }
        let paused = recording.pausedMotion
        return WorkoutDistanceSource.leading(
            gps: computed.distanceMeters ?? recording.location?.distanceMeters ?? 0,
            pedometer: min(paused.pedometerDistance(recording.pedometerDistanceMeters), cap),
            footPod: min(paused.footPodDistance(recording.footPodDistanceMeters), cap)
        )
    }

    /// Finalize stage 3 — elevation gain/loss (barometric post-process, GPS-accumulator fallback).
    ///
    /// Elevation: post-hoc processing of the raw CMAltimeter sample
    /// buffer via BarometricAltitudeProcessor. The live
    /// `recording.location.elevationGainMeters` accumulator is only a ticker-
    /// display estimate — the authoritative persisted value comes
    /// from running the full algorithm once at finalize (symmetric
    /// moving-average smoother, then a 2 m hysteresis threshold on the
    /// smoothed signal, matching Strava's published barometer rule).
    ///
    /// When the barometer ran for the session, use the processed
    /// value. When it didn't (pre-iPhone-6 device, simulator,
    /// permission denied), fall back to the GPS-altitude accumulator
    /// that the location manager maintained internally — less
    /// accurate but non-zero.
    func applyElevationMetrics(to metadata: inout WorkoutMetadata) {
        let started = recording.location
        guard let location = started, location.barometerAvailable, !location.barometricSamples.isEmpty else {
            let gain = started?.elevationGainMeters ?? 0
            metadata.elevationGainMeters = gain
            metadata.elevationLossMeters = started?.elevationLossMeters ?? 0
            debugLog("[Elevation] no barometer available — using GPS-altitude accumulator: gain=\(Int(gain))m")
            return
        }
        let processed = BarometricAltitudeProcessor.process(samples: location.barometricSamples)
        metadata.elevationGainMeters = processed.gainMeters
        metadata.elevationLossMeters = processed.lossMeters
        debugLog("[Elevation] barometric post-processed: gain=\(Int(processed.gainMeters))m, loss=\(Int(processed.lossMeters))m from \(processed.smoothedSampleCount) samples")
    }

    /// Finalize stage 4 — analyzer-computed metrics, recognized-route name, HRR samples.
    func applyAnalyzerMetrics(to metadata: inout WorkoutMetadata, computed: WorkoutMetadata, hrrSamples: [HRRSample]) {
        metadata.gpsPolyline = computed.gpsPolyline
        metadata.gpsFixTimes = computed.gpsFixTimes
        metadata.gpsSegmentStarts = computed.gpsSegmentStarts
        metadata.splits = computed.splits
        metadata.luciaTRIMP = computed.luciaTRIMP
        // Record the saved-library route name (if any)
        // so per-route history queries can filter past sessions for
        // "the same loop." Only set when a route was actually bound;
        // unbound / one-off GPX runs leave this nil so they don't
        // pollute "Daily 1" averages. Whether the route may be Apple
        // Health's goes with the name, which stays off iCloud then.
        metadata.recognizedRouteName = recording.routeName
        metadata.recognizedRouteFromAppleHealth = recording.routeFromAppleHealth
        metadata.hrTSS = computed.hrTSS
        metadata.decouplingPercent = computed.decouplingPercent
        metadata.efficiencyFactor = computed.efficiencyFactor
        metadata.hrrSamples = hrrSamples.isEmpty ? nil : hrrSamples
    }

    /// Finalize stage 6 — power aggregates: average, NP, VI, IF, power-TSS.
    ///
    /// Power aggregates (nil if no foot-pod power was captured). Average
    /// is a plain mean of per-tick watts; normalized is the 4th-root
    /// mean-4th-power of a 30 s rolling mean — standard TrainingPeaks
    /// definition. Peak is the single highest instantaneous reading.
    ///
    /// Variability Index = NP / Avg. 1.00 = steady-state TT, > 1.10
    /// = real surges (intervals, rolling course). Adds context to
    /// every NP reading without needing an FTP anchor.
    func applyPowerAggregates(to metadata: inout WorkoutMetadata, sport: Sport, startDate: Date, stopDate: Date) {
        guard let avgPower = recording.power.average else { return }
        metadata.averagePowerWatts = avgPower
        metadata.peakPowerWatts = recording.power.peak
        // Normalized power reads power, which the HR backfill leaves alone.
        let np = WorkoutSessionLifecycle.computeNormalizedPower(samples: recording.samples)
        metadata.normalizedPowerWatts = np
        if let np, np > 0, avgPower > 0 {
            metadata.variabilityIndex = np / avgPower
        }
        guard let ftp = WorkoutAIContextBuilder.sportFTP(for: sport, settings: settings), ftp > 0, let np else { return }
        applyFTPAnchoredMetrics(
            to: &metadata, ftp: ftp, np: np,
            durationSeconds: activeDurationSeconds(startDate: startDate, stopDate: stopDate)
        )
    }

    /// Recorded time with pauses left out: the ticker counts only while the
    /// workout runs. Wall-clock start to stop stands in when no tick counted.
    func activeDurationSeconds(startDate: Date, stopDate: Date) -> TimeInterval {
        recording.elapsedSeconds > 0 ? Double(recording.elapsedSeconds) : stopDate.timeIntervalSince(startDate)
    }

    /// Finalize stage 7 — route-history TRIMP fallback estimate.
    ///
    /// Route-history TRIMP fallback. When the strap drops on a known daily
    /// route the recorded TRIMP can come out meaninglessly low (e.g. 2), so
    /// the load is inferred from (a) the GPS shape matching a saved route
    /// and (b) prior sessions on that same route. `WorkoutRecoveryService` does
    /// the same for crash-recovered workouts; sessions that finalize
    /// cleanly with bad HR data need it too, so it runs on every
    /// finalize: if the saved
    /// route matches and either recorded TRIMP is missing or
    /// suspiciously low vs prior runs, surface an estimate
    /// alongside the measured value. The summary UI already
    /// renders `extrapolatedTRIMP` + confidence + route name.
    ///
    /// (When a power meter is attached we already compute Coggan
    /// powerTSS in `applyPowerAggregates` — that's the more accurate
    /// HR-free intensity proxy and runs independently of this estimator.)
    func applyRouteTRIMPEstimate(to metadata: inout WorkoutMetadata, sport: Sport) {
        guard let estimate = RouteTRIMPEstimator.estimate(
            track: recording.location?.track ?? [],
            sport: sport,
            recordedTRIMP: metadata.luciaTRIMP,
            recordedDistance: metadata.distanceMeters,
            archive: core.archive,
            savedRouteStore: services.savedRouteStore
        ) else { return }
        metadata.extrapolatedTRIMP = estimate.estimatedTRIMP
        metadata.extrapolationConfidence = estimate.confidence
        metadata.extrapolationRouteName = estimate.routeName
        metadata.extrapolationRouteFromAppleHealth = estimate.routeMayBeFromAppleHealth
        debugLog("[WorkoutRecorder.finalize] Route TRIMP estimate: \(String(format: "%.0f", estimate.estimatedTRIMP)) (recorded=\(metadata.luciaTRIMP.map { String(format: "%.0f", $0) } ?? "nil"), conf=\(String(format: "%.2f", estimate.confidence)), priorDominant=\(estimate.priorDominant))")
    }

    /// Finalize stage 8 — Concept2 PM5 rowing telemetry.
    func applyRowingTelemetry(to metadata: inout WorkoutMetadata, sport: Sport) {
        // Rowing-specific telemetry from Concept2 PM5. Captured here at
        // finalize time rather than per-tick because these fields are
        // session-summary in nature — strokeCount is monotonic, drag
        // factor stable, average split is whatever the PM5 reports at
        // the end. Without persisting these, the rower's most-meaningful
        // numbers (split pace, total strokes, drag setting they used)
        // would evaporate the moment they tap Stop.
        if sport == .row {
            let erg = services.concept2Manager
            metadata.strokeCount = erg.strokeCount
            metadata.dragFactor = erg.dragFactor
            metadata.averageSplitSecPer500m = Self.averageSplitSecPer500m(
                movingSeconds: recording.elapsedSeconds,
                distanceMeters: min(recording.motionDistanceMeters, recording.distanceCapMeters ?? .infinity)
            )
        }
    }

    /// Moving time over distance, per 500 m. A mean of the per-second paces
    /// over-weighted the slow stretches.
    static func averageSplitSecPer500m(movingSeconds: Int, distanceMeters: Double) -> Double? {
        guard movingSeconds > 0, distanceMeters > 0 else { return nil }
        return Double(movingSeconds) / distanceMeters * 500
    }
}

// MARK: - File-scope helpers
//
// Each names no member of `WorkoutFinalizer` and calls nothing on it, so
// none needs to be inside the type.

@MainActor
/// IF = NP/FTP — Allen & Coggan, Training and Racing with a Power Meter.
///
/// Coggan power-TSS: (NP/FTP)² × duration_hours × 100. 100 is calibrated
/// so 1 hour at FTP = 100 TSS.
/// TSS = (t·NP·IF)/(FTP·3600)·100 = IF²·hours·100 — Allen & Coggan.
/// `durationSeconds` is the recorded time without pauses: a paused stretch
/// carries no power and must not add load.
private func applyFTPAnchoredMetrics(
    to metadata: inout WorkoutMetadata,
    ftp: Int,
    np: Double,
    durationSeconds: TimeInterval
) {
    let durationHours = durationSeconds / 3600.0
    let intensityFactor = np / Double(ftp)
    metadata.intensityFactor = intensityFactor
    metadata.powerTSS = intensityFactor * intensityFactor * durationHours * 100.0
    metadata.ftpAtTimeOfSession = ftp
}
