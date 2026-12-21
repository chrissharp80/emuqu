// Heart rate into the workout each tick: the strap's HR observation, its beats
// and readings, and the Watch-routed strap fallback with its clock alignment.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutTicker {
    /// The strap link already publishes a heart rate the HRV path consumes.
    /// Observe it through `ObservationLoop` and mirror the latest value into
    /// `workoutHR` for the UI. Changes arrive as a main-actor hop rather than
    /// through a run-loop mode, so the mirror keeps updating while the user is
    /// touching the screen.
    func observeHeartRate() {
        hrSubscription = ObservationLoop.observe(self, initial: true, read: { $0.core.strapLink.currentHeartRate }, onChange: { ticker, newHR in
            ticker.mirrorStrapHeartRate(newHR)
        })
    }

    /// Ends the strap-HR observation `observeHeartRate` started.
    func stopObservingHeartRate() {
        hrSubscription?.cancel()
        hrSubscription = nil
    }

    private func mirrorStrapHeartRate(_ newHR: Int?) {
        workoutHR.currentHR = newHR
        signals.hrFromWrist = false
        guard let newHR else { return }
        workoutHR.raisePeak(to: newHR, fromWrist: false)
    }

    /// Tick stage — DFA ingest of the new RR slice + median-smoothed HR derivation (or analyzer clock tick).
    func ingestStrapBeatsAndDeriveHR(buffer: [RRPoint]) {
        guard buffer.count > capture.lastIngestedPointCount else {
            // No new beats this tick. Still advance the analyzer's clock so
            // its status can report "strap silent for N seconds" — otherwise
            // the UI would read "warming up" forever after a strap drop.
            dfa.tick()
            return
        }
        dfa.ingest(points: Array(buffer[capture.lastIngestedPointCount ..< buffer.count]))
        if let derivedHR = Array(buffer.suffix(8)).medianHeartRateBPM {
            workoutHR.currentHR = derivedHR
            signals.hrFromWrist = false
            workoutHR.raisePeak(to: derivedHR, fromWrist: false)
            signals.lastStrapHRAt = Date()  // strap is alive
        }
        capture.lastIngestedPointCount = buffer.count
    }

    /// Tick stage: the strap's own heart rate, when it sent one no buffered
    /// beat accounts for.
    ///
    /// A Verity Sense keeps sending its heart rate while `StrapPPIFilter`
    /// rejects every PPI interval (motion-flagged, high error estimate:
    /// common while running). No beat reaches the buffer then, so the strap
    /// would read as silent after `HRArbitration.wristFallbackSilenceSec`
    /// and the live HR and the samples would lose a heart rate the strap is
    /// still sending. Its reading keeps the strap live from the time it
    /// arrived and is the heart rate on display; only accepted intervals
    /// feed RR and HRV. A strap workout only: on any other, the linked
    /// strap's reading is not the workout's heart rate.
    func adoptStrapHeartRateReading() {
        guard lifecycle.activeHRSource == .strap,
              let reading = Self.newStrapReading(
                  hr: core.strapLink.currentHeartRate, at: core.strapLink.currentHeartRateAt, lastStrapHRAt: signals.lastStrapHRAt
              )
        else { return }
        signals.lastStrapHRAt = reading.at
        workoutHR.currentHR = reading.hr
        signals.hrFromWrist = false
        workoutHR.raisePeak(to: reading.hr, fromWrist: false)
    }

    /// The strap's reading when it is newer than the last strap heart rate
    /// the workout took (from a beat or an earlier reading); nil otherwise.
    static func newStrapReading(hr: Int?, at readingAt: Date?, lastStrapHRAt: Date?) -> (hr: Int, at: Date)? {
        guard let hr, hr > 0, let readingAt, readingAt > (lastStrapHRAt ?? .distantPast) else { return nil }
        return (hr, readingAt)
    }

    /// Tick stage — Watch direct-strap fallback: drain queued RR, synthesize points, feed DFA + live HR.
    ///
    /// Watch direct-strap fallback. When the iPhone-paired
    /// Polar is silent BUT the Watch is paired directly to a chest
    /// strap (`WatchStrapConnector` forwards HR + RR over WCSession),
    /// consume those samples here. They feed both the live HR display
    /// AND the DFA pipeline so HRV metrics still resolve when the
    /// phone can't see the strap directly. Drains a queue (see the
    /// bridge's `drainPendingWatchStrapRR`) so dense beat bursts
    /// don't lose samples to a simple overwrite.
    ///
    /// Only while the phone's own strap stream is silent. A strap holds a link
    /// to the phone and one to the Watch at once, so both streams carry the
    /// same beats; taking the Watch's as well would count every beat twice. The
    /// queue is still drained, so beats from a stretch the phone covered are
    /// not replayed when it next drops.
    ///
    /// Each queued beat carries when it ended by the Watch's clock
    /// (`WatchStrapBeat`), so beats from several samples keep the time
    /// between them. Beats left from a batch more than 10 s old (the ticks
    /// stopped while the app was suspended) are kept at their own times and
    /// go into the series, but not into the live α1 or the live heart rate,
    /// which they no longer describe.
    func consumeWatchRoutedStrapFallback() {
        guard let watchStrapAt = watchBridge.latestWatchStrapAt else { return }
        let drainedWatchRR = watchBridge.drainPendingWatchStrapRR()
        guard !drainedWatchRR.isEmpty, !phoneStrapIsLive else { return }
        let newPoints = synthesizeWatchRoutedPoints(drainedWatchRR)
        guard !newPoints.isEmpty else { return }
        capture.watchRouted.points.append(contentsOf: newPoints)
        guard Date().timeIntervalSince(watchStrapAt) < 10 else { return }
        dfa.ingest(points: newPoints)
        applyWatchRoutedHR()
    }

    /// Moves the Watch beats' clock up to the batch's place in the workout.
    private func alignWatchClock(toWallMs wallMs: Int64) {
        guard let start = lifecycle.sessionStartDate else { return }
        let sinceStart = wallMs - Int64(start.timeIntervalSince1970 * 1000)
        capture.watchRouted.cumulativeMs = max(capture.watchRouted.cumulativeMs, sinceStart)
    }

    /// When the phone's strap stream started, in epoch milliseconds: the zero
    /// of the phone beats' `wallClockMs`. The workout start stands in when
    /// no stream ran.
    private var streamClockBaseEpochMs: Int64 {
        let base = core.strapStream.streamingStartTime ?? lifecycle.sessionStartDate
        return Int64((base?.timeIntervalSince1970 ?? 0) * 1000)
    }

    private var phoneStrapIsLive: Bool {
        signals.lastStrapHRAt.map { Date().timeIntervalSince($0) < 5 } ?? false
    }

    /// Synthesize RRPoints for the beats the Watch carried, each starting
    /// where the Watch's clock puts it (`WatchStrapBeat.endEpochMs` less its
    /// interval), never before the beat ahead of it ended. A gap between two
    /// samples stays in both clocks, so the break check
    /// (`TimeDomainAnalyzer.isRecordingBreak`) sees it. `t_ms` here is only
    /// for the live readout; `WorkoutRRMerge` orders the finished series by
    /// wall clock and rebuilds it.
    ///
    /// `wallClockMs` is milliseconds since the strap stream started, the
    /// clock the phone's own beats carry, so the two can be interleaved.
    ///
    /// Every beat has been through `WatchPayloadBounds.plausibleRRMillis`,
    /// so every value is finite and inside the RR band before `Int(...)`;
    /// the ones it rejected yield no beat and mark the next one
    /// (`WatchStrapBeat.placed`).
    private func synthesizeWatchRoutedPoints(_ beats: [WatchStrapBeat]) -> [RRPoint] {
        let base = streamClockBaseEpochMs
        let hr = WatchPayloadBounds.plausibleHeartRate(watchBridge.latestWatchStrapHR)
        let lastEnd = capture.watchRouted.lastEndEpochMs
        let placed = WatchStrapBeat.placed(beats, after: lastEnd, removedBefore: &capture.watchRouted.removedSinceLastBeat)
        return placed.map { beat in
            alignWatchClock(toWallMs: beat.startEpochMs)
            let point = RRPoint(
                t_ms: capture.watchRouted.cumulativeMs, rr_ms: beat.rrMs, wallClockMs: beat.startEpochMs - base,
                hr: hr, followsRemovedBeat: beat.followsRemovedBeat
            )
            capture.watchRouted.cumulativeMs += Int64(beat.rrMs)
            capture.watchRouted.lastEndEpochMs = beat.startEpochMs + Int64(beat.rrMs)
            return point
        }
    }

    /// Fold the Watch-routed strap HR into the live display +
    /// peak tracking when this path produces beats. Without this, a Polar
    /// drop with Watch-routed RR ingestion still leaves the user staring at a
    /// stale HR number, because the wrist-HR fallback in
    /// `arbitrateHRSourceAndRunWatchdog` only fires when `signals.lastStrapHRAt` is
    /// older than 10 s — and we'd want it FRESH (so the cache survives) but
    /// also need the display to update.
    ///
    /// `capture.watchRouted.lastAt` is a separate freshness timestamp so the
    /// silent-strap detector treats Polar-direct and Watch-routed channels as
    /// independent. Reusing `signals.lastStrapHRAt` would mask a true Polar drop with
    /// stale freshness from the Watch path and break the wrist-HR tier.
    private func applyWatchRoutedHR() {
        if let strapHR = WatchPayloadBounds.plausibleHeartRate(watchBridge.latestWatchStrapHR) {
            workoutHR.currentHR = strapHR
            signals.hrFromWrist = false
            workoutHR.raisePeak(to: strapHR, fromWrist: false)
        }
        capture.watchRouted.lastAt = Date()
    }
}
