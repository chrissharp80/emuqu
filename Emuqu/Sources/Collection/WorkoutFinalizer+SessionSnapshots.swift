// What the finished session carries besides its metrics: the analysis snapshot,
// its state classification, and the AI-context and training-load snapshots.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutFinalizer {
    /// Finalize stage 9 — one-shot analysis snapshot build.
    func attachAnalysisSnapshot(
        to metadata: inout WorkoutMetadata,
        sport: Sport,
        rrPoints: [RRPoint],
        startDate: Date,
        stopDate: Date,
        userMaxHR: Int
    ) {
        // Build the one-shot analysis snapshot. This pre-computes every
        // derivation the summary UI + PDF + AI context would otherwise
        // re-run on each render (α1 stats, zone distribution, splits
        // bests, derived economy metrics, narratives). Stored on the
        // session so subsequent reads are pure lookups.
        let snapshotInputs = WorkoutAnalysisSnapshotBuilder.Inputs(
            sport: sport,
            durationSec: activeDurationSeconds(startDate: startDate, stopDate: stopDate),
            distanceMeters: metadata.distanceMeters,
            elevationGainMeters: metadata.elevationGainMeters,
            elevationLossMeters: metadata.elevationLossMeters,
            meanHR: rrPoints.isEmpty ? nil : 60_000.0 / (rrPoints.reduce(0.0) { $0 + Double($1.rr_ms) } / Double(rrPoints.count)),
            userMaxHR: userMaxHR,
            bodyWeightKg: settings.effectiveBodyWeightKg, activeKilocalories: metadata.activeKilocalories,
            samples: metadata.samples ?? [],
            splits: metadata.splits ?? [],
            load: metadata.preferredTrainingLoad(ftp: .current(settings), heartRate: WorkoutLoadRestingHR.anchors)?.value,
            decouplingPercent: metadata.decouplingPercent
        )
        metadata.analysisSnapshot = WorkoutAnalysisSnapshotBuilder.build(snapshotInputs)
    }

    /// Finalize stage 10 — session-state classification + metadata/series/endDate attach.
    ///
    /// Workouts always reach the archive as `.complete`, with a
    /// `partialDataReason` flag when HR coverage is below the
    /// 60-beat usefulness floor. Landing sub-60-beat workouts as
    /// `.failed` hides them from the dashboard and blocks iCloud
    /// sync — a strap-died-mid-walk produces a session that exists
    /// on disk but is invisible everywhere a user would look for
    /// it. Surfacing them with the
    /// "Estimated — strap dropout" badge is more honest than
    /// silently dropping the data.
    ///
    /// A session under a minute of active time with no HR, no movement and
    /// few samples is a different case: almost certainly an accidental Start
    /// tap (`WorkoutAccidentalStart`). It goes to `.failed`, which
    /// `archive(session:)` does not write on its own: the summary says it was
    /// not saved and offers to save it. The time is the wall clock less the
    /// pauses (`activeSeconds`), so a long workout whose ticker was suspended
    /// with the phone locked is saved like any other, and that time is stored
    /// as its duration (`WorkoutMetadata.activeSeconds`).
    func classifySessionAndAttachData(
        session: inout HRVSession,
        metadata: inout WorkoutMetadata,
        series: RRSeries?,
        rrPoints: [RRPoint],
        stopDate: Date,
        activeSeconds: TimeInterval
    ) {
        let accidental = WorkoutAccidentalStart.isAccidental(
            beats: rrPoints.count, distanceMeters: metadata.distanceMeters,
            sampleCount: metadata.samples?.count ?? 0, activeSeconds: activeSeconds
        )
        if accidental {
            session.state = .failed
        } else {
            session.state = .complete
            // A dropout needs a strap that sent something. A workout with no
            // beats at all never had one (no strap, or Watch heart rate), and
            // the summary already says strap data is unavailable.
            if !rrPoints.isEmpty, rrPoints.count < 60 {
                metadata.partialDataReason = .strapDisconnected
            }
        }
        metadata.activeSeconds = activeSeconds
        session.workoutMetadata = metadata
        session.rrSeries = series
        session.endDate = stopDate
    }

    /// Finalize stage 11 — flat AI-context snapshot from the live broker.
    func attachAIContextSnapshot(to session: inout HRVSession, sport: Sport, stopDate: Date) {
        // The broker is cleared when stop() tears the live services down,
        // before finalize runs, so its last snapshot was kept for this at
        // that point. String-only values for third-party JSON-export
        // interop; not surfaced anywhere in the UI, included in the data
        // export so external integrators see exactly what the AI was reading
        // when it generated coaching for this session.
        if let liveSnap = recording.liveSnapshot {
            session.aiContext = sessionLifecycle.buildAiContextSnapshot(liveSnap, sport: sport, stopDate: stopDate)
        }
    }

    /// Finalize stage 12 — training-load snapshot attach, bounded by the 1.5 s timeout race.
    ///
    /// Attach training-load snapshot at finalize.
    /// Without this the post-workout PDF / Holistic Daily Report
    /// / Coach Report email show "no training-load snapshot" and
    /// can't deliver TSB/ACWR-aware recommendations. We intentionally
    /// use forMorningReading: false so today's earlier load contributions
    /// are included. This workout itself is not: the snapshot is taken
    /// before `archive(session:)` writes it (and before its Apple Health
    /// export), so neither the warm cache nor the cold archive + HealthKit
    /// merge has it yet. The stored ATL/CTL/TSB is the load the user
    /// brought into this workout. Mirrors the recovery-session attach in
    /// DeviceRecordingSession+DownloadAssembly.swift, including the
    /// user's VO2max override / opt-out handling.
    func attachTrainingSnapshot(to session: inout HRVSession, stopDate: Date) async {
        let s = settings
        guard s.enableTrainingLoadIntegration else { return }
        guard var context = await resolveFinalizeTrainingContext(stopDate: stopDate) else { return }
        if let override = s.vo2MaxOverride {
            context.vo2Max = override
        } else if !s.useHealthKitVO2Max {
            context.vo2Max = nil
        }
        session.trainingSnapshot = context
    }

    /// Prefer the warm incremental TrainingMetricsCache
    /// (instant) over a COLD `calculateTrainingLoad` racing a 1.5s wall
    /// clock. That race drops the training snapshot on ~every
    /// workout finalize (and the HRR/training context with it), because a
    /// cold 180-day HealthKit fetch rarely finishes in 1.5s at stop time.
    /// `current` is the app's now-anchored value (forMorningReading:false
    /// semantics — includes today) and is kept warm by the dashboard/AI.
    /// Only fall back to the bounded cold fetch when the cache is cold.
    ///
    /// That fallback is bounded with a 1.5 s timeout. HealthKit's 12-month
    /// training-load query has no time bound of its own, so a slow cold query
    /// would hold `stop()` mid-finalize with the lifecycle already at
    /// `.finalizing`: the End button silently no-ops and the UI looks frozen.
    /// If training-load doesn't complete in 1.5 s, the snapshot is skipped for
    /// this session; the next session (or any later view that calls
    /// calculateTrainingLoad) gets a fresh one. Strictly better than the user
    /// losing the workout entirely. A load Apple Health did not answer
    /// (`answeredTrainingLoad`) is skipped the same way, rather than frozen
    /// from the archive's workouts alone.
    private func resolveFinalizeTrainingContext(stopDate: Date) async -> TrainingContext? {
        if let live = services.trainingMetricsCache.current, live.atl > 0 || live.ctl > 0 {
            return Self.trainingContext(fromCached: live, relativeTo: stopDate)
        }
        let training = core.training
        guard let load = await Self.runWithTimeout(seconds: 1.5, {
            await training.answeredTrainingLoad(forMorningReading: false, relativeTo: Date())
        }) ?? nil else {
            debugLog("[WorkoutRecorder.finalize] cache cold AND cold training load unanswered or past 1.5s — saving without trainingSnapshot")
            return nil
        }
        return TrainingContext(from: load, relativeTo: stopDate)
    }

    /// The warm cache as a snapshot. `yesterdayTrimp` is the TRIMP of the day
    /// before `stopDate` from the cache's daily series: the same day the
    /// HealthKit path (`TrainingContext(from:relativeTo:)`) stores, so the
    /// field means one thing whichever path ran. The cache carries no
    /// days-since-hard-workout or recent-workout list, so those stay nil.
    private static func trainingContext(fromCached live: TrainingMetrics, relativeTo stopDate: Date) -> TrainingContext {
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: stopDate))
        return TrainingContext(
            atl: live.atl, ctl: live.ctl, tsb: live.tsb,
            yesterdayTrimp: yesterday.flatMap { live.dailyTrimp[$0] } ?? 0,
            vo2Max: live.vo2MaxLatest, daysSinceHardWorkout: nil, recentWorkouts: nil
        )
    }
}
