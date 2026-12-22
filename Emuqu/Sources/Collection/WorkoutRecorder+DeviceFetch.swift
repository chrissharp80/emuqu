import Foundation

// Finalize's side: fetching the strap's recording and merging it.

extension WorkoutRecorder {
    /// Result of the pure gate deciding whether workout finalize needs the
    /// H10 device-internal recording at all, or whether the BLE streaming
    /// buffer is already dense enough on its own.
    enum DeviceFetchDecision: Equatable {
        /// Streaming captured at least this fraction of expected beats →
        /// the device fetch would be pure waiting for a near-duplicate.
        static let skipFetchDensityThreshold = 0.95
        /// Mean RR must exceed this (ms) for the density estimate to be
        /// trusted. An integer mean RR ≤ 300 ms means avg HR ≥ 200 bpm —
        /// an artifact-dominated buffer, not a usable density baseline.
        static let minPlausibleAvgRRMs = 300
        /// Workouts at or under this many seconds always fetch — too little
        /// data for the density estimate to mean anything.
        static let minElapsedSecForDensityCheck: TimeInterval = 60
        /// A stretch at least this long that the stream did not receive is a
        /// dropout (`BeatTimeline.arrivalJitterMs`), whose beats only the
        /// strap's recording holds.
        static let fillableGapMs = BeatTimeline.arrivalJitterMs
        /// The stream's last beat ends up to a notification batch before the
        /// stop arrives; a shortfall at the end within this is not a gap.
        static let stopArrivalSlackMs: Int64 = 5_000

        /// Streaming density ≥ threshold — return the streaming buffer
        /// as-is. Payload feeds the shell's skip log line.
        case skipFetch(density: Double, expectedBeats: Double)
        /// Dense enough, but the stream has a gap the strap's recording
        /// fills: the recording is downloaded and merged, never marked saved
        /// from the stream (the next arming would clear it).
        case fetchForGap(longestGapMs: Int64)
        /// Pull the device recording. `belowThresholdDensity` is non-nil
        /// when the density math ran and came in under the threshold (the
        /// shell logs it); nil when the check wasn't applicable (short
        /// workout, empty buffer, or implausible mean RR).
        case fetch(belowThresholdDensity: Double?)
    }

    /// Skip the H10 internal-recording fetch when the
    /// BLE streaming buffer already captured ≥95% of expected beats and
    /// missed no stretch of `fillableGapMs` or more.
    /// The Polar firmware paces the exercise-data download at
    /// ~1-2 minutes per 30-min recording; the user perceives that
    /// wait as "workout takes forever to stop" because the
    /// "Finalizing…" spinner stays up the whole time. The device
    /// fetch exists to fill streaming gaps; when there
    /// are no gaps it's pure waiting for a near-duplicate stream.
    ///
    /// Expected beats = elapsed_sec × (avg_hr / 60). Average HR
    /// derived from the streaming buffer's mean RR (integer division,
    /// matching the original inline math).
    ///
    /// Density alone does not show the stream whole: a 95% stream of a
    /// 30-minute workout can miss 90 seconds in one dropout. Only a stream
    /// with no gap of `fillableGapMs` or more (`longestGapMs`,
    /// `longestUnreceivedMs`) skips the download; one with a gap fetches.
    ///
    /// Pure: no clock, no BLE, no logging — the caller measures elapsed
    /// time, sums `rr_ms` and measures the longest gap, this decides.
    static func deviceFetchDecision(
        streamingPointCount: Int,
        elapsedSec: TimeInterval,
        summedRRMs: Int,
        longestGapMs: Int64
    ) -> DeviceFetchDecision {
        guard elapsedSec > DeviceFetchDecision.minElapsedSecForDensityCheck,
              streamingPointCount > 0
        else { return .fetch(belowThresholdDensity: nil) }
        let avgRR = summedRRMs / streamingPointCount
        guard avgRR > DeviceFetchDecision.minPlausibleAvgRRMs else {
            return .fetch(belowThresholdDensity: nil)
        }
        let avgHR = 60_000.0 / Double(avgRR)
        let expectedBeats = elapsedSec * (avgHR / 60.0)
        let density = Double(streamingPointCount) / expectedBeats
        guard density >= DeviceFetchDecision.skipFetchDensityThreshold else {
            return .fetch(belowThresholdDensity: density)
        }
        guard longestGapMs < DeviceFetchDecision.fillableGapMs else {
            return .fetchForGap(longestGapMs: longestGapMs)
        }
        return .skipFetch(density: density, expectedBeats: expectedBeats)
    }

    /// The longest stretch the stream did not receive, in ms: between two
    /// beats (`BeatTimeline.untimedMs`, leaving out the time before a beat
    /// that follows one the sensor removed, which was received), or from the
    /// last beat's end to the stop beyond `stopArrivalSlackMs`. The whole
    /// workout for an empty stream.
    static func longestUnreceivedMs(_ points: [RRPoint], elapsedMs: Int64) -> Int64 {
        guard let last = points.last else { return elapsedMs }
        let times = BeatTimeline.ms(points)
        let inner = points.indices.dropFirst()
            .filter { !points[$0].isAfterRemovedBeat }
            .map { BeatTimeline.untimedMs(before: $0, times: times, points: points) }
            .max() ?? 0
        let lastEnd = (times.last ?? 0) + Int64(last.rr_ms)
        let trailing = elapsedMs - lastEnd - DeviceFetchDecision.stopArrivalSlackMs
        return max(inner, trailing, 0)
    }

    /// What the strap's own recording adds to the save, and whether it is
    /// still to be stopped once the workout is saved.
    struct StrapAtStop {
        /// The beats the workout is saved with.
        let points: [RRPoint]
        /// True when this workout armed the strap's recording and the stream
        /// held every beat, so the save did not wait on the strap: the
        /// recording is stopped after the summary shows
        /// (`StrapRecordingCoordinator.stopRecordingAfterSave`).
        let stopAfterSave: Bool
        /// The downloaded strap beats the workout window left out
        /// (`boundedToWorkoutWindow`), kept as a backup before the
        /// recording is marked saved; empty when nothing was downloaded.
        let droppedByWindow: [RRPoint]
    }

    /// Fetch the H10's internal recording (if any) and merge with the
    /// BLE-streamed beats, when the stream lacks beats the recording holds
    /// (`shouldFetchDeviceRecording`). The decision reads the stream alone, so a
    /// stream that holds every beat is saved without a word to the strap:
    /// its recording is stopped after the save (`stopAfterSave`), and a strap
    /// that does not answer cannot hold the summary back. Returns the
    /// streaming buffer untouched when no internal recording exists or the
    /// merge can't produce more data than streaming alone.
    ///
    /// For a download, a strap whose link dropped before the stop is
    /// reconnected first (bounded), the same as the overnight morning:
    /// without it the strap would be neither stopped nor downloaded and would
    /// keep recording off-body. The recording counts from the moment it was
    /// armed, which can be well into the workout (arming waits for the link,
    /// and may first clear an old recording); its own start places it on the
    /// workout's clock before the window bound and the merge, as crash
    /// recovery places it. Unshifted, every strap beat would sit that many
    /// seconds early and the merge's 50 ms duplicate check would keep both
    /// copies of the same beat.
    func strapRecordingAtStop(
        session: HRVSession?,
        streamingPoints: [RRPoint],
        startDate: Date,
        stopDate: Date
    ) async -> StrapAtStop {
        guard strapRecordsThisWorkout() else { return StrapAtStop(points: streamingPoints, stopAfterSave: false, droppedByWindow: []) }
        guard shouldFetchDeviceRecording(streamingPoints: streamingPoints, startDate: startDate, stopDate: stopDate) else {
            return StrapAtStop(points: streamingPoints, stopAfterSave: true, droppedByWindow: [])
        }
        let transfer = core.strapRecorder.beginTransfer()
        defer { core.strapRecorder.endTransfer(transfer) }
        guard await strapIsBackForTransfer(transfer) else { return StrapAtStop(points: streamingPoints, stopAfterSave: false, droppedByWindow: []) }
        let merged = await mergeWorkoutRRWithDeviceFetch(
            session: session, streamingPoints: streamingPoints, startDate: startDate, stopDate: stopDate, transfer: transfer
        )
        return StrapAtStop(points: merged.points, stopAfterSave: false, droppedByWindow: merged.droppedByWindow)
    }

    /// The download and merge for a stream that lacks beats, with the
    /// downloaded beats the workout window left out. `transfer` is the stop's,
    /// begun before its reconnect.
    private func mergeWorkoutRRWithDeviceFetch(
        session: HRVSession?,
        streamingPoints: [RRPoint],
        startDate: Date,
        stopDate: Date,
        transfer: StrapTransfer
    ) async -> (points: [RRPoint], droppedByWindow: [RRPoint]) {
        debugLog("[Recorder.finalize] fetching H10 internal RR for workout merge…")
        guard let recording = await core.strapRecorder.fetchRecordingIfAvailable(recordedSince: startDate, transfer: transfer),
              !recording.points.isEmpty
        else {
            debugLog("[Recorder.finalize] H10 fetch returned no points — using streaming only (\(streamingPoints.count) beats)")
            return (streamingPoints, [])
        }
        let onClock = recording.points(onClockOf: startDate, fallbackStart: lifecycle.deviceBackupArmedAt)
        let window = boundedToWorkoutWindow(onClock, startDate: startDate, stopDate: stopDate)
        guard !window.kept.isEmpty else {
            debugLog("[Recorder.finalize] no H10 points fell inside workout window — using streaming only (\(streamingPoints.count) beats)")
            return (streamingPoints, window.dropped)
        }
        let merged = selectMergedWorkoutRR(
            streamingPoints: streamingPoints, bounded: window.kept, session: session, startDate: startDate
        )
        return (merged, window.dropped)
    }

    /// A strap workout whose backup was armed, or whose strap says it is
    /// recording.
    private func strapRecordsThisWorkout() -> Bool {
        lifecycle.activeHRSource == .strap
            && (lifecycle.deviceBackupArmedAt != nil || core.strapRecorder.device.isRecordingOnDevice)
    }

    /// The strap is brought back if the link dropped, so it can be
    /// downloaded at all.
    private func strapIsBackForTransfer(_ transfer: StrapTransfer) async -> Bool {
        guard await core.strapRecorder.reconnectForTransfer(transfer) else {
            debugLogExternal("The strap didn't come back after the workout, so its own recording couldn't be stopped or read — using the live stream. The strap keeps recording until it is next connected, when the Record screen offers to recover it.", cause: .strap)
            return false
        }
        return true
    }

    /// Density gate is pure — see `deviceFetchDecision` for the
    /// rationale (skip the slow H10 download when streaming
    /// already captured ≥95% of expected beats and missed no stretch).
    /// This shell measures the window, sums the buffer, and logs the
    /// decision.
    ///
    /// Skipping the DOWNLOAD does not skip the STOP: a skipped download
    /// returns `stopAfterSave`, and the recording is stopped once the
    /// workout is saved. Otherwise every high-density workout would end with
    /// the H10 internal recording running off-body for hours (the user
    /// removed the strap; it keeps recording, then blocks the next session as
    /// "strap used by another session").
    private func shouldFetchDeviceRecording(
        streamingPoints: [RRPoint],
        startDate: Date,
        stopDate: Date
    ) -> Bool {
        let elapsedSec = stopDate.timeIntervalSince(startDate)
        switch Self.deviceFetchDecision(
            streamingPointCount: streamingPoints.count,
            elapsedSec: elapsedSec,
            summedRRMs: streamingPoints.reduce(0) { $0 + $1.rr_ms },
            longestGapMs: Self.longestUnreceivedMs(streamingPoints, elapsedMs: Int64(elapsedSec * 1000))
        ) {
        case let .skipFetch(density, expectedBeats):
            debugLog("[Recorder.finalize] skipping H10 fetch — streaming density \(String(format: "%.0f%%", density * 100)) (\(streamingPoints.count) beats / \(Int(expectedBeats)) expected); the strap's recording is stopped after the save")
            return false
        case let .fetchForGap(longestGapMs):
            debugLog("[Recorder.finalize] streaming dense enough but missed \(longestGapMs / 1000)s in one gap — pulling H10 internal recording to fill it")
            return true
        case let .fetch(belowThresholdDensity):
            if let density = belowThresholdDensity {
                debugLog("[Recorder.finalize] streaming density \(String(format: "%.0f%%", density * 100)) below 95% threshold — pulling H10 internal recording to fill gaps")
            }
            return true
        }
    }

    /// Reset to idle after the user dismisses the post-workout summary.
    ///
    /// Also stops the Polar streaming session if it's still alive — the
    /// post-stop HRR capture task keeps the stream open for up to 120 s
    /// to sample HR at +60 / +120 s, which means a user who closes the
    /// summary and immediately starts another workout would otherwise
    /// hit a `strapBusy` throw because `strapStream.isStreaming == true`.
    /// An accidental start the user leaves without saving has its backups
    /// retired here (`WorkoutSessionLifecycle.discardNotArchived`): leaving
    /// the summary that said it was not saved is the user's choice.
    ///
    /// Calling `stopStreaming()` here is safe — the HRR task is already
    /// holding any samples it captured before this point, so the data
    /// in the archive is whatever was recoverable in the time window
    /// the user gave us.
    ///
    /// Only this recorder's own stream is stopped (its start matches
    /// `ownedStrapStreamStart`). The summary can be dismissed long after the
    /// HRR window closed, from the Watch, while an overnight or quick reading
    /// started since is buffering on the same manager; stopping that stream
    /// would drop the rest of its beats.
    func acknowledgeFinished() {
        guard lifecycle.phase == .finished else { return }
        session.discardNotArchived()
        lifecycle.finishedSession = nil
        lifecycle.saveOutcome = nil
        lifecycle.phase = .idle
        let stream = core.strapStream
        guard stream.isStreaming else { return }
        guard let ownStart = lifecycle.ownedStrapStreamStart, stream.streamingStartTime == ownStart else {
            debugLog("[WorkoutRecorder] acknowledgeFinished — the strap is buffering for another session; leaving it running")
            return
        }
        _ = stream.stopStreaming()
        debugLog("[WorkoutRecorder] acknowledgeFinished — stopped lingering Polar stream")
    }

    /// `acknowledgeFinished` for a Watch Done tapped at `tappedAt`, applied
    /// only when it was tapped after the workout now finished ended
    /// (`controlIsCurrent`): a Done queued for an earlier workout's summary,
    /// delivered late, must not dismiss this one or retire its backups.
    func acknowledgeFinishedFromWatch(tappedAt: Date?) {
        guard Self.controlIsCurrent(tappedAt: tappedAt, lastChange: lifecycle.finishedSession?.endDate) else {
            return debugLog("[WorkoutRecorder] Watch Done tapped before this workout ended: ignored")
        }
        acknowledgeFinished()
    }

    /// `acknowledgeFinished` for the summary of `workoutId` only. A caller
    /// that suspended first (a delete from the summary) may resume after
    /// another workout finished and owns the summary; that one is left.
    func acknowledgeFinished(of workoutId: UUID) {
        guard lifecycle.finishedSession?.id == workoutId else {
            debugLog("[WorkoutRecorder] acknowledgeFinished — another workout's summary is showing; leaving it")
            return
        }
        acknowledgeFinished()
    }
}

// MARK: - File-scope helpers
//
// Each names no member of `WorkoutRecorder` and calls nothing on it, so none needs
// to be inside the type.

@MainActor
private func selectMergedWorkoutRR(
    streamingPoints: [RRPoint],
    bounded: [RRPoint],
    session: HRVSession?,
    startDate: Date
) -> [RRPoint] {
    let sessionId = (session ?? HRVSession(startDate: startDate, sessionType: .workout)).id
    guard let selection = DataSourceSelector.selectBestSource(
        streamingPoints: streamingPoints, internalPoints: bounded,
        sessionId: sessionId, sessionStart: startDate
    ) else {
        // Both too short to judge: the recovery tie-break keeps each one's span.
        let kept = SessionRecoveryMath.longerRecording(existing: streamingPoints, strapRR: bounded)
        debugLog("[Recorder.finalize] DataSourceSelector returned nil — streaming \(streamingPoints.count) + device \(bounded.count) → \(kept.count) beats")
        return kept
    }
    debugLog("[Recorder.finalize] workout RR merged: streaming=\(streamingPoints.count) device=\(bounded.count) → \(selection.points.count) (\(selection.source.rawValue))")
    return selection.points
}

@MainActor
/// Time-bound to the workout window, each beat at its real start
/// (`BeatTimeline`): a Verity Sense recording's beat clock leaves out its
/// rejected intervals, so by `t_ms` its beats from after the stop still fit.
/// The beats are already on the workout's clock
/// (`StrapRecording.points(onClockOf:)` shifted them by the arming delay).
/// A beat that starts after the stop is left out: a Watch End dated
/// by the tap reaches the phone later, and the strap kept recording until it
/// arrived, the same cut the streamed beats get
/// (`WorkoutAnalyzer.rrPoints(_:endingAt:sessionStart:)`).
///
/// This is also a paranoia guard for the case where
/// `clearAnyExistingExercises()` failed before this workout and the H10
/// still has unrelated samples (e.g. last night's overnight) attached to
/// the same fetch.
///
/// `dropped` is exactly the beats the window left out, on the same clock,
/// so the caller can keep them before the strap's copy is marked saved.
func boundedToWorkoutWindow(_ devicePoints: [RRPoint], startDate: Date, stopDate: Date) -> (kept: [RRPoint], dropped: [RRPoint]) {
    let workoutDurationMs = MillisecondOffset.between(stopDate, and: startDate, fallback: 0)
    let timed = Array(zip(devicePoints, BeatTimeline.ms(devicePoints)))
    let isInside: ((RRPoint, Int64)) -> Bool = { $0.1 >= 0 && $0.1 <= workoutDurationMs }
    let kept = timed.filter(isInside).map(\.0)
    let dropped = timed.filter { !isInside($0) }.map(\.0)
    if !dropped.isEmpty {
        debugLog("[Recorder.finalize] H10 fetch returned \(devicePoints.count) points, \(dropped.count) outside workout window — left out of the workout")
    }
    return (kept, dropped)
}
