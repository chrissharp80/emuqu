// Heart rate the strap missed, backfilled from Apple Health and the Watch's
// wrist samples, and the per-second samples attached to the workout.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutFinalizer {
    /// Finalize stage 5 — Apple Watch HR backfill + per-second samples attach.
    ///
    /// Apple Watch HR fallback at finalize: when the strap drops mid-workout
    /// (e.g. an AirPods route change forces a BLE renegotiation) and the live
    /// Watch-HR bridge isn't streaming because the Watch app isn't open, the
    /// workout would otherwise finish with most heartRate fields nil.
    ///
    /// The Apple Watch generates HR samples to HealthKit every
    /// 5–10 s on the wrist regardless of whether our Watch app is
    /// running. We can't recover RR-level variability from those
    /// samples (HRV needs strap-grade RR), but we CAN fill in HR for
    /// every workout sample whose `heartRate` is nil — which fills the
    /// HR chart and everything read from the per-second rows (zone
    /// breakdown, sample-based HR figures) that would otherwise look
    /// mostly empty. It does not touch TRIMP or hrTSS: stage 1 computes
    /// those from the RR beats alone, and nothing recomputes them from the
    /// filled rows, so a workout short of beats is scored by the lower
    /// tiers of the training-load ladder (`TrainingLoadPrecedence`).
    ///
    /// Backfill rules:
    ///   • only fill nil heartRate values (don't overwrite real
    ///     strap data with smoothed wrist HR)
    ///   • only accept HealthKit samples within ±15 s of the row's
    ///     timestamp (Watch HR is sparse; further away is guesswork)
    ///   • only run when the row count is large enough to matter
    ///     (skip quick walks where there'd be nothing to fix)
    ///
    /// The per-second time series is then persisted so the post-summary can
    /// draw real HR / pace / cadence charts and CSV/TCX exports can emit
    /// per-row metrics instead of just GPS. An empty array means "no data
    /// captured at all" — stored as nil so older sessions without the field
    /// look identical.
    ///
    /// Every row whose heart rate came from Apple Health — the HealthKit
    /// backfill here, the Watch's wrist HR shown live while a strap workout's
    /// strap was silent (`recording.wristHROffsets`), or the Watch's wrist HR
    /// for a Watch-sourced workout — is listed in `healthKitHROffsets`, so the
    /// iCloud upload leaves it out. Every row whose distance or pace the
    /// pedometer measured is listed in `pedometerOffsets`, so a provider that
    /// may train on its input is not given it.
    ///
    /// With the samples attached, each split gets its mean α1
    /// (`WorkoutAnalyzer.enrichSplitsWithAlpha1`, the step
    /// `splitsEnrichedWithAlpha1` runs after α1 re-analysis). The split windows
    /// are walked along the recorded track itself, the one the splits were cut
    /// from, rather than the stored polyline.
    func backfillHRAndAttachSamples(metadata: inout WorkoutMetadata, startDate: Date, stopDate: Date) async {
        let backfillResult = await Self.backfillWorkoutHRFromHealthKit(
            samples: recording.samples, sessionStart: startDate, sessionEnd: stopDate,
            pauses: recording.pauseTimeline, heartRate: core.heartRate
        )
        let filledCount = backfillResult.filledOffsets.count
        let samples = filledCount > 0 ? backfillResult.samples : recording.samples
        if filledCount > 0 {
            debugLog("[WorkoutRecorder.finalize] Backfilled \(filledCount) HR samples from HealthKit (Apple Watch) — strap had \(backfillResult.strapCount), now \(backfillResult.strapCount + filledCount) of \(samples.count) rows have HR")
        }
        metadata.samples = samples.isEmpty ? nil : samples
        metadata.healthKitHROffsets = Self.healthKitHROffsets(
            samples: samples, backfilled: backfillResult.filledOffsets + recording.wristHROffsets,
            source: recording.activeHRSource
        )
        metadata.pedometerOffsets = WorkoutMetadata.pedometerOffsets(recording.pedometerOffsets, in: samples)
        if let splits = metadata.splits, let samples = metadata.samples {
            metadata.splits = WorkoutAnalyzer.enrichSplitsWithAlpha1(
                splits: splits, samples: samples, startDate: startDate, track: recording.location?.track ?? []
            )
        }
    }

    /// Splice Apple Watch HR (via HealthKit) into a
    /// workout's per-second sample series wherever the strap was silent.
    ///
    /// Returns the modified samples, the `offsetSec` of each row it filled,
    /// and the strap's row count, so the caller can mark the filled rows and
    /// log what happened. The raw `samples` array is preserved when there's
    /// nothing to fill (HealthKit returned empty, no nil rows, etc.) so
    /// the existing analyses are deterministic for the strap-only case.
    ///
    /// Each row is matched at its wall-clock time (`pauses` adds back the
    /// paused stretches its `offsetSec` leaves out).
    ///
    /// The HealthKit fetch is bounded by a 3 s timeout. The HealthKit
    /// cold-start can take hundreds of ms; we'd rather skip backfill than
    /// hold up the finalize path (which already faces an iOS
    /// background-task budget).
    static func backfillWorkoutHRFromHealthKit(
        samples: [WorkoutSample],
        sessionStart: Date,
        sessionEnd: Date,
        pauses: PauseTimeline = PauseTimeline(),
        heartRate: HeartRateHealthQueries
    ) async -> (samples: [WorkoutSample], filledOffsets: [Int], strapCount: Int) {
        let strapCount = samples.filter { $0.heartRate != nil }.count
        // Nothing to fill — short-circuit before paying for the
        // HealthKit query.
        guard samples.count - strapCount > 0 else { return (samples, [], strapCount) }
        let healthKitSamples = await wristHRSamples(from: sessionStart, to: sessionEnd, heartRate: heartRate)
        guard !healthKitSamples.isEmpty else { return (samples, [], strapCount) }

        var filledOffsets: [Int] = []
        var output = samples
        for (idx, row) in samples.enumerated() where row.heartRate == nil {
            let rowTime = pauses.wallClock(forOffset: row.offsetSec, sessionStart: sessionStart)
            guard let hr = Self.nearestHealthKitHR(to: rowTime, in: healthKitSamples) else { continue }
            output[idx] = row.withHeartRate(Int(hr.rounded()))
            filledOffsets.append(row.offsetSec)
        }
        return (output, filledOffsets, strapCount)
    }

    /// The `offsetSec` of every row whose heart rate came from Apple Health,
    /// sorted, or nil when none did. A Watch-sourced workout's live heart rate
    /// is the Watch's wrist HR, read from its HealthKit workout session, so
    /// every row with a heart rate counts; a strap workout counts only the
    /// rows the HealthKit backfill filled.
    static func healthKitHROffsets(
        samples: [WorkoutSample],
        backfilled: [Int],
        source: WorkoutRecorder.HRSource
    ) -> [Int]? {
        var offsets = Set(backfilled)
        if source == .watch {
            offsets.formUnion(samples.lazy.filter { $0.heartRate != nil }.map(\.offsetSec))
        }
        return offsets.isEmpty ? nil : offsets.sorted()
    }

    /// The wrist HR to backfill with (`HeartRateHealthQueries.answeredHeartRateSamples`,
    /// bounded at `wristHRWaitSec`). A read that failed or timed out is logged
    /// apart from one that found no samples or may not read heart rate; each
    /// leaves the rows the strap missed without heart rate, as a Watch that
    /// has not synced yet does, and nothing is stored to say Health had none.
    private static func wristHRSamples(
        from sessionStart: Date,
        to sessionEnd: Date,
        heartRate: HeartRateHealthQueries
    ) async -> [(date: Date, hr: Double)] {
        let read = await runWithTimeout(seconds: wristHRWaitSec) {
            await heartRate.answeredHeartRateSamples(from: sessionStart, to: sessionEnd)
        }
        guard let samples = read ?? nil else {
            debugLog("[WorkoutRecorder.backfill] HealthKit HR read failed or did not answer within \(wristHRWaitSec) s — no wrist HR backfill", level: .warning)
            return []
        }
        if samples.isEmpty {
            debugLog("[WorkoutRecorder.backfill] HealthKit had 0 HR samples in [\(sessionStart), \(sessionEnd)] — wrist HR may be unavailable")
        }
        return samples
    }

    /// How long the finalize waits for the wrist HR read: the HealthKit cold
    /// start can take hundreds of ms, and End must not be held longer than
    /// this.
    private static let wristHRWaitSec: TimeInterval = 3.0

    /// Find nearest HealthKit sample within ±15 s. Watch wrist HR
    /// is typically every 5–10 s during activity, so 15 s lets us
    /// bridge a single missed sample without inventing data when
    /// there's a real gap.
    private static func nearestHealthKitHR(to rowTime: Date, in healthKitSamples: [(date: Date, hr: Double)]) -> Double? {
        var bestHR: Double?
        var bestDelta: TimeInterval = 15.0
        for hkSample in healthKitSamples {
            let delta = abs(hkSample.date.timeIntervalSince(rowTime))
            if delta < bestDelta {
                bestDelta = delta
                bestHR = hkSample.hr
            }
        }
        return bestHR
    }
}
