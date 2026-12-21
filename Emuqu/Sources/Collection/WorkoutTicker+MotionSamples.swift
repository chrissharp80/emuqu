// Motion, distance and power mirrored each tick, the per-second sample it
// records, the live pace and the cap on samples kept in memory.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutTicker {
    /// Tick stage — mirrors location / pedometer / foot pod / PM5 into the motion observable + power tallies.
    ///
    /// Distance: there is no precedence order. The live value is the
    /// LARGEST of foot pod, GPS and pedometer distance
    /// (`WorkoutDistanceSource.leading`, the rule the saved workout keeps),
    /// so no source gets clipped — GPS reads zero indoors, where a
    /// treadmill's foot pod or the pedometer still measures. A connected foot
    /// pod wins only when it reports the most distance. The sensor that led
    /// is kept beside it (`motion.distanceSource`).
    ///
    /// Cadence precedence:
    ///   1. Foot pod (direct stride measurement)
    ///   2. Pedometer (iPhone motion coprocessor estimate)
    ///
    /// Rower sport: the PM5's distance, cadence (stroke rate) and power win
    /// over the other sources whenever it reports them. Power comes only
    /// from the PM5 on `.row`. Distance and cadence do not: while the PM5
    /// reports no distance (not linked yet, or dropped) the usual
    /// max-of-sources distance stands in, and while it reports no stroke
    /// rate the foot-pod / pedometer cadence does. Stroke rate surfaces in
    /// the same field used by the live UI — the cadence label flips to
    /// "spm" on the row sport in the recording view.
    func mirrorMotionAndPowerSensors() {
        motion.footPodActive = sensors.footPod.connectionState == .connected
        let isRow = lifecycle.currentSession?.sport == .row
        let erg = isRow ? services.concept2Manager : nil
        mirrorDistance(ergMeters: erg?.distanceMeters)
        motion.elevationGainMeters = sensors.startedLocation?.elevationGainMeters ?? 0
        mirrorLiveTrackIfChanged()
        motion.stepCount = sensors.pedometer.stepCount
        motion.cadenceStepsPerMin = (isRow ? erg?.currentStrokeRateSPM() : nil)
            ?? sensors.footPod.currentCadenceStepsPerMin()
            ?? sensors.pedometer.cadenceStepsPerMin
        tallyPower(isRow ? erg?.currentPowerWatts() : sensors.footPod.currentPowerWatts())
    }

    /// The erg's distance on a rower while it reports one, else the leading
    /// distance (`WorkoutDistanceSource.leading`), each with its sensor.
    private func mirrorDistance(ergMeters: Double?) {
        if let ergMeters {
            (motion.distanceMeters, motion.distanceSource) = (ergMeters, .erg)
            return
        }
        let paused = lifecycle.pausedMotion
        let leading = WorkoutDistanceSource.leading(
            gps: sensors.startedLocation?.distanceMeters ?? 0,
            pedometer: paused.pedometerDistance(sensors.pedometer.distanceMeters),
            footPod: paused.footPodDistance(sensors.footPodDistanceMeters())
        )
        (motion.distanceMeters, motion.distanceSource) = (leading.meters, leading.source)
    }

    /// The map's track, set only when a fix was added or replaced: setting
    /// the observed array each second would redraw the whole polyline of a long
    /// workout even while standing still.
    private func mirrorLiveTrackIfChanged() {
        let track = sensors.startedLocation?.track ?? []
        let shown = motion.liveTrack
        guard shown.count != track.count || shown.last !== track.last else { return }
        motion.liveTrack = track
    }

    /// Power (watts). Captures running totals for the post-summary's
    /// avg / normalized / peak figures. Normalized power is computed on
    /// finalize from the full sample series, not here. Rower power
    /// comes from the PM5; foot-pod power covers run / walk / hike;
    /// FTMS bike trainers route through the foot-pod manager too.
    ///
    /// While paused the live reading is still shown but not tallied, the
    /// same rule as the per-second samples, so an idle 0 W during a rest
    /// stop does not dilute the stored average power. While recording, 0 W
    /// (coasting) is a reading and counts; a foot-pod reading older than
    /// `FootPodManager.readingStaleAfter`, or a PM5 stroke older than
    /// `Concept2Manager.strokeStaleAfter`, is no reading (each manager's
    /// `currentPowerWatts`), so a meter that went quiet, or an erg resting
    /// after its last stroke, does not have its last watts counted every
    /// second.
    private func tallyPower(_ liveWatts: Int?) {
        guard let w = liveWatts else {
            motion.powerWatts = nil
            return
        }
        motion.powerWatts = w
        guard !lifecycle.isPaused else { return }
        capture.power.add(w)
    }

    /// Tick stage — per-second WorkoutSample capture (skipped while paused).
    ///
    /// Sampled 1 Hz. Persisted to WorkoutMetadata.samples on finalize so
    /// post-summary can render real charts (HR over time, pace, cadence)
    /// AND exports can attach per-row metrics instead of just GPS.
    ///
    /// Skipped while paused — otherwise the chart would have a flat-line
    /// valley during a rest stop that looks like the user crashed to 0
    /// pace. Paused samples intentionally fall off the series so the
    /// resume point sits right up against the pre-pause sample.
    ///
    /// A row whose heart rate is the Watch's wrist HR has its offset added to
    /// `capture.wristHROffsets`, and one whose distance or pace the pedometer
    /// measured to `capture.pedometerOffsets`.
    func capturePerSecondSample() {
        guard !lifecycle.isPaused, let sport = lifecycle.currentSession?.sport else { return }
        capture.workoutSamples.append(makeSample(sport: sport, paceSecPerKm: signals.currentPaceSecPerKm))
        if signals.hrFromWrist, workoutHR.currentHR != nil {
            capture.wristHROffsets.append(lifecycle.elapsedSeconds)
        }
        if rowFromPedometer {
            capture.pedometerOffsets.append(lifecycle.elapsedSeconds)
        }
        capWorkoutSampleMemory()
    }

    /// Whether this second's row carries the pedometer's distance or a pace
    /// measured from it.
    private var rowFromPedometer: Bool {
        (motion.distanceSource == .pedometer && motion.distanceMeters > 0)
            || (signals.livePace.measuredByPedometer(leadingDistance: motion.distanceSource) && signals.currentPaceSecPerKm != nil)
    }

    /// What measured the live distance and pace this second.
    var liveDistanceSources: LiveDistanceSources {
        LiveDistanceSources(
            current: motion.distanceSource, pace: signals.livePace,
            rowsIncludePedometer: !capture.pedometerOffsets.isEmpty
        )
    }

    /// Values that are not finite numbers are recorded as missing
    /// (`finiteValuesOnly`): the archive cannot encode NaN or infinity.
    private func makeSample(sport: Sport, paceSecPerKm: Double?) -> WorkoutSample {
        WorkoutSample(
            offsetSec: lifecycle.elapsedSeconds, heartRate: workoutHR.currentHR,
            distanceMeters: motion.distanceMeters > 0 ? motion.distanceMeters : nil,
            paceSecPerKm: paceSecPerKm, cadenceStepsPerMin: motion.cadenceStepsPerMin,
            altitudeMeters: sensors.startedLocation?.currentLocation?.altitude, alpha1: dfa.currentAlpha1,
            mets: WorkoutSessionLifecycle.estimateMETs(
                sport: sport, paceSecPerKm: paceSecPerKm, heartRate: workoutHR.currentHR,
                userMaxHR: settingsProvider().effectiveMaxHR
            ),
            powerWatts: motion.powerWatts
        ).finiteValuesOnly
    }

    /// Tick stage — feeds this tick's distances and speeds to `signals.livePace`.
    ///
    /// A paused tick clears it: a pause is not a pace, and the window must not
    /// span it. The rower's odometer is its only distance.
    func updateLivePace() {
        guard !lifecycle.isPaused, let sport = lifecycle.currentSession?.sport else {
            signals.livePace.reset()
            return
        }
        let paused = lifecycle.pausedMotion
        let outdoors = sport.usesGPS
        signals.livePace.update(LivePaceEstimator.Reading(
            now: Date(), distanceMeters: motion.distanceMeters,
            gpsMeters: outdoors ? sensors.location.distanceMeters : nil,
            pedometerMeters: LivePaceEstimator.countsSteps(sport) ? paused.pedometerDistance(sensors.pedometer.distanceMeters) : nil,
            footPodSpeedMS: sensors.footPod.currentSpeedMS(),
            gps: outdoors ? sensors.location.currentLocation.map(LivePaceEstimator.GPSSpeed.init) : nil
        ))
    }

    /// Most workout samples held in memory: one is appended ~1 Hz, so this is
    /// 12 h, a ceiling a normal-length workout never reaches.
    static let maxWorkoutSamples = 60 * 60 * 12

    /// Defensive memory cap (`maxWorkoutSamples`). Past it (a session left
    /// running for days) the OLDEST rows go, unlike the strap's RR buffer,
    /// which stops taking beats at its cap: dropped RR beats would have
    /// nowhere to come back from. Each sample carries an absolute
    /// `offsetSec`, so dropping the head doesn't corrupt the rest, and the
    /// crash-recovery backup finds the rows it has not written by that key,
    /// so it keeps every row, the dropped ones included. The drop is marked
    /// (`WorkoutCapture.sampleHeadTrimmed`), so finalize reads the dropped
    /// rows back from that backup before the archive write.
    private func capWorkoutSampleMemory() {
        guard capture.workoutSamples.count > Self.maxWorkoutSamples else { return }
        capture.workoutSamples.removeFirst(capture.workoutSamples.count - Self.maxWorkoutSamples)
        capture.sampleHeadTrimmed = true
        capture.wristHROffsets = Self.offsets(capture.wristHROffsets, keptFrom: capture.workoutSamples.first?.offsetSec)
    }

    /// The offsets at or after the first row still held; all of them when
    /// no row is.
    static func offsets(_ offsets: [Int], keptFrom firstOffset: Int?) -> [Int] {
        guard let firstOffset else { return offsets }
        return offsets.filter { $0 >= firstOffset }
    }
}
