import Foundation
import UIKit

// The stop and finalize path. `stop()` and its helpers are the second half of
// the recorder's lifecycle: tear down live services, merge the RR buffers,
// archive, and hand off to the detached HRR capture. The two halves share
// stored state but no logic.

extension WorkoutRecorder {

    /// Stop the session, archive immediately, and transition to `.finished`.
    ///
    /// Critical UX point: the summary must appear **instantly** when the user
    /// taps Stop. HRR capture takes up to 120 seconds, so it never runs on
    /// that path.
    ///
    /// Flow:
    ///   1. Stop the strap + location immediately.
    ///   2. HRR capture starts in a DETACHED background task, timed from the
    ///      stop, so a save that waits on the strap cannot make it miss its
    ///      +60 s reading.
    ///   3. Build + archive the session with whatever we have. The strap's
    ///      own recording is downloaded first only when the stream lacks
    ///      beats it holds (`strapRecordingAtStop`); a complete stream is
    ///      saved at once.
    ///   4. Show the summary (state = .finished).
    ///   5. When the HRR samples arrive they are written to the archived
    ///      session, and the notifier bumps the archive version so the
    ///      summary view can refresh if still open.
    ///   6. A strap recording the save did not need is stopped
    ///      (`StrapRecordingCoordinator.stopRecordingAfterSave`), with the summary
    ///      already up.
    ///
    /// The finalize is entry-stamped. Combined
    /// with the per-step `[Recorder.stop] step=…` lines and the
    /// "[WorkoutRecorder] archived session …" line at the end of
    /// `archive()`, we get a complete "where did the time go" trail in the
    /// debug log, down to the step a hang is in. Without this stamp, a hang
    /// inside the very first synchronous call (cancelling sensors, tearing down
    /// the strap) is invisible.
    ///
    /// The workout correlation scope is closed LAST. Everything before it —
    /// the merge, the archive write, the sync hand-off — belongs to this
    /// workout and reads better tagged with it. The detached HRR task
    /// deliberately outlives the scope: it can run for two minutes after the
    /// user has moved on, and tagging its lines as part of a finished workout
    /// would misrepresent when they happened.
    ///
    /// The finalize runs under a `BackgroundTaskAssertion`: once `stop()` tears
    /// the session down, nothing keeps the app scheduled, leaving the
    /// training-load and archive work with no background budget, and iOS can
    /// SIGKILL the app seconds after End. The assertion asks for the full
    /// budget (~30 s); its expiration handler ends the task, so running out
    /// suspends the app rather than getting it killed. A free no-op in the
    /// foreground.
    ///
    /// Stopped while paused (by hand or by auto-pause), the pause ends at the
    /// stop, so it is saved with the others and Apple Health counts the
    /// paused tail as paused, not as moving.
    ///
    /// `requestedStop` is when the user ended the workout, for an End that
    /// can reach the phone after it (a Watch End queued out of range); nil
    /// ends it now. The workout ends at that time, held between its start
    /// and now (`stopDate(requested:startedAt:now:)`), and what was recorded
    /// after it is left out (`settleStopTime`).
    func stop(requestedStop: Date? = nil) async {
        guard case .recording = lifecycle.phase else { return }
        let finalizeStartedAt = Date()
        debugLog("[Recorder.stop] entry — phase flipping to .finalizing")
        let bgTask = BackgroundTaskAssertion(name: "WorkoutRecorder.stop")
        defer { bgTask.end() }
        await enterSavingState()
        tearDownLiveWorkoutServices()
        let stopDate = Self.stopDate(requested: requestedStop, startedAt: lifecycle.sessionStartDate, now: finalizeStartedAt)
        let cut = settleStopTime(stopDate, now: finalizeStartedAt)
        let endHR = heartRateAtStop(stopDate: stopDate, now: finalizeStartedAt)
        let hrrRun = startHRRCapture(stopDate: stopDate, endHR: endHR)
        let strapAtStop = await gatherFinalRRPoints(stopDate: stopDate, cut: cut)
        capture.collectedPoints = strapAtStop.points
        cancelStrapSubscriptionsAfterStop()
        let finished = await runFinalize(
            rrPoints: capture.collectedPoints, droppedByWindow: strapAtStop.droppedByWindow,
            stopDate: stopDate, startedAt: finalizeStartedAt
        )
        await settleAfterFinalize(finished: finished.session, saveOutcome: finished.saveOutcome, startedAt: finalizeStartedAt)
        await finishAfterSave(hrrRun, finished: finished, stopStrap: strapAtStop.stopAfterSave)
    }

    /// The steps after the summary shows: the HRR write-back, the end of the
    /// workout's log scope, and the stop of a strap recording the save did not
    /// need, which goes on the saved record only when the workout saved.
    private func finishAfterSave(
        _ hrrRun: HRRCaptureRun, finished: (session: HRVSession, saveOutcome: WorkoutSaveOutcome), stopStrap: Bool
    ) async {
        launchHRRRearchive(hrrRun, finished: finished.session)
        launchActiveEnergyWriteBack(finished: finished.session)
        lifecycle.endWorkoutCorrelation()
        guard stopStrap else { return }
        await core.strapRecorder.stopRecordingAfterSave(streamHoldsIt: finished.saveOutcome == .saved)
    }

    /// The heart rates this workout's recovery drops are measured from: the
    /// rate at Stop, and the peak, the highest per-second heart rate (the
    /// "Peak HR" the summary shows) or the rate at Stop when that is higher.
    /// Both are kept with the readings; Settings chooses which one is shown
    /// (`WorkoutMetadata.hrrReadings(shownFrom:)`). `fromWatch` is set when
    /// either is the Watch's wrist HR (`wristOffsets`), which the iCloud copy
    /// leaves out (`[HRRSample].measured(from:)`). A peak the strap read on
    /// any row is the strap's.
    nonisolated static func hrrReference(
        stopHR: Int, stopFromWatch: Bool, samples: [WorkoutSample], wristOffsets: [Int]
    ) -> HRRReference {
        let sampledPeak = samples.compactMap(\.heartRate).max() ?? 0
        guard sampledPeak > stopHR else {
            return HRRReference(stopHR: stopHR, peakHR: stopHR, fromWatch: stopFromWatch)
        }
        let wrist = Set(wristOffsets)
        let peakFromWatch = !samples.contains { $0.heartRate == sampledPeak && !wrist.contains($0.offsetSec) }
        return HRRReference(stopHR: stopHR, peakHR: sampledPeak, fromWatch: stopFromWatch || peakFromWatch)
    }

    /// The reference heart-rate recovery is measured from: the rate when
    /// exercise stopped, not the session's highest. Cole 1999 (NEJM), the
    /// source of the 12 bpm threshold, takes the rate at peak exercise of a
    /// maximal test, which is where that test ends; after intervals and a
    /// cool-down the session maximum was minutes earlier, and recovery from
    /// it read as an 80 bpm drop when the last minute fell 15.
    ///
    /// With the rate comes whether it is the Watch's wrist HR
    /// (`stopHeartRateIsWrist`), which the recovery measured from it carries.
    /// The rate is nil when there is none to measure from.
    private func heartRateAtStop(stopDate: Date, now: Date) -> (hr: Int?, fromWatch: Bool) {
        let readingTimes = [signals.lastStrapHRAt, capture.watchRouted.lastAt, watchBridge.latestWatchHRAt]
        let lastRow = capture.workoutSamples.last(where: { $0.heartRate != nil })
        let hr = Self.heartRateAtStop(
            live: workoutHR.currentHR, lastSampled: lastRow?.heartRate,
            lastReadingAt: readingTimes.compactMap { $0 }.max(), stopDate: stopDate, now: now
        )
        let fromWatch = Self.stopHeartRateIsWrist(
            live: workoutHR.currentHR, liveFromWrist: signals.hrFromWrist,
            lastSampledOffset: lastRow?.offsetSec, wristOffsets: capture.wristHROffsets
        )
        return (hr, fromWatch)
    }

    /// Whether the rate at Stop is the Watch's wrist HR: the live reading's
    /// source when there is one, else whether the last sampled row's heart
    /// rate was wrist HR (`capture.wristHROffsets`).
    nonisolated static func stopHeartRateIsWrist(live: Int?, liveFromWrist: Bool, lastSampledOffset: Int?, wristOffsets: [Int]) -> Bool {
        if let live, live > 0 { return liveFromWrist }
        guard let lastSampledOffset else { return false }
        return wristOffsets.contains(lastSampledOffset)
    }

    /// How old the newest heart-rate reading may be at Stop and still count
    /// as the rate at Stop: the silence after which the recorder itself stops
    /// treating the strap as live (`HRArbitration.wristFallbackSilenceSec`,
    /// 10 s). The strap sends a reading about every second and the Watch's
    /// wrist HR every few seconds, so a live source is always inside it; the
    /// heart rate falls fastest in the first seconds after exercise, so a
    /// reading much older than that is not the rate at Stop.
    nonisolated static let stopHRMaxAgeSec: TimeInterval = WorkoutTicker.HRArbitration.wristFallbackSilenceSec

    /// The rate at Stop: the live reading, else the last per-second sample
    /// with one, but only while some source (the strap, the Watch-routed
    /// strap, the Watch's wrist HR) sent a reading within `stopHRMaxAgeSec`
    /// of Stop. Otherwise nil, which skips the capture: a recovery measured
    /// from a rate the strap stopped sending minutes earlier is not one.
    /// Also nil for a stop dated more than `stopHRMaxAgeSec` before `now` (a
    /// Watch End that arrived late): the rate on display is the one at
    /// arrival, and the recovery window after the stop has already passed.
    nonisolated static func heartRateAtStop(live: Int?, lastSampled: Int?, lastReadingAt: Date?, stopDate: Date, now: Date) -> Int? {
        guard now.timeIntervalSince(stopDate) <= stopHRMaxAgeSec else {
            debugLog("[Recorder.stop] stop dated \(Int(now.timeIntervalSince(stopDate))) s ago: heart-rate recovery is not measured")
            return nil
        }
        guard let lastReadingAt, stopDate.timeIntervalSince(lastReadingAt) <= stopHRMaxAgeSec else {
            debugLog("[Recorder.stop] no heart rate within \(Int(stopHRMaxAgeSec)) s of Stop: heart-rate recovery is not measured")
            return nil
        }
        if let live, live > 0 { return live }
        return lastSampled
    }

    /// Post-finalize housekeeping: battery accounting, breadcrumb archive,
    /// state reset, and the flip to `.finished` that reveals the summary,
    /// which shows `saveOutcome` (a workout not saved yet says so). An
    /// accidental start left unsaved is said on the Watch too.
    private func settleAfterFinalize(finished: HRVSession, saveOutcome: WorkoutSaveOutcome, startedAt: Date) async {
        await chargeStrapBatteryUsage()
        archiveBreadcrumbTrailIfNeeded(finished: finished)
        resetRecorderStateAfterStop()
        lifecycle.finishedSession = finished
        lifecycle.saveOutcome = saveOutcome
        if saveOutcome == .notArchived { watchBridge.sendWorkoutSaveState(notSaved: true) }
        lifecycle.phase = .finished
        debugLog("[Recorder.stop] phase=.finished save=\(saveOutcome) (total elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s)")
        disconnectFootPodPostWorkout()
    }

    /// Pull the H10's internal exercise recording for this workout and use
    /// it to fill BLE-streaming gaps, through the same composite path the
    /// overnight pipeline uses (DataSourceSelector). Strap source only, and
    /// only when this workout armed the strap's backup — a Verity Sense
    /// can't record and stream at once, so none is armed there. Only a
    /// recording that started after the workout did is taken, and its beats
    /// are moved onto the workout's clock by the recording's own start; the
    /// window bound inside the merge drops anything past the workout's end.
    ///
    /// For a stop dated earlier than it arrived (`cut`), the streamed beats
    /// after the stop are left out (`WorkoutAnalyzer.rrPoints(_:endingAt:sessionStart:)`).
    private func gatherFinalRRPoints(stopDate: Date, cut: Bool) async -> StrapAtStop {
        let startDate = lifecycle.sessionStartDate ?? stopDate
        let streamed = snapshotAndMergeRRBuffers()
        return await strapRecordingAtStop(
            session: lifecycle.currentSession,
            streamingPoints: cut ? WorkoutAnalyzer.rrPoints(streamed, endingAt: stopDate, sessionStart: startDate) : streamed,
            startDate: startDate,
            stopDate: stopDate
        )
    }

    /// Enters `.finalizing` and gives "Saving workout…" one frame to draw.
    /// The finalize that follows runs on the main thread and holds the screen
    /// for seconds; without the pause the button showed nothing until the
    /// summary appeared.
    private func enterSavingState() async {
        lifecycle.phase = .finalizing
        _ = await pauseUnlessCancelled(seconds: 0.05)
    }

    /// `hrrSamples` is empty here — it's populated asynchronously after the
    /// archive by `launchHRRRearchive`.
    private func runFinalize(
        rrPoints: [RRPoint], droppedByWindow: [RRPoint], stopDate: Date, startedAt: Date
    ) async -> (session: HRVSession, saveOutcome: WorkoutSaveOutcome) {
        debugLog("[Recorder.stop] step=finalizeSession (rrPoints=\(rrPoints.count), elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s)")
        let finished = await finalizer.finalizeSession(rrPoints: rrPoints, stopDate: stopDate, hrrSamples: [])
        noteOwnStrapDownloadSaved(finished.saveOutcome, of: finished.session.id, droppedByWindow: droppedByWindow, stopDate: stopDate)
        // Used once, by this finalize.
        capture.wristHROffsets = []
        lifecycle.liveSnapshotAtStop = nil
        debugLog("[Recorder.stop] step=finalizeSession done (elapsed=\(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s)")
        return finished
    }

    /// The strap recording downloaded for a saved strap workout is in the
    /// archive. A Watch or no-HR workout armed none: a recording downloaded
    /// since its start is another session's (a strap-only nap beside it),
    /// still to be saved, and marking it saved let the next arming clear the
    /// strap's only copy.
    ///
    /// The downloaded beats the workout window left out (strap beats after a
    /// stop dated before the download) are kept as a backup first
    /// (`RawRRBackup.keepDroppedBeats`); when that write fails the recording
    /// is not marked saved, so the strap keeps its copy.
    func noteOwnStrapDownloadSaved(
        _ outcome: WorkoutSaveOutcome, of workoutId: UUID, droppedByWindow: [RRPoint], stopDate: Date
    ) {
        guard outcome == .saved, lifecycle.activeHRSource == .strap else { return }
        let workoutStart = lifecycle.sessionStartDate ?? stopDate
        let deviceId = core.strapRecorder.linkState.connectedDeviceId
        guard core.rawBackup.keepDroppedBeats(
            droppedByWindow, leftOutOf: workoutId, workoutStart: workoutStart, deviceId: deviceId
        ).isOnDisk else {
            debugLog("[Recorder.stop] Strap recording not marked saved: the beats the workout window left out are not on disk, so the strap keeps its copy", level: .warning)
            return
        }
        core.strapRecorder.device.noteDownloadsSaved(recordedSince: workoutStart)
    }

    /// stop() — teardown fan-out: ticker, GPS, pedometer, Zwift advertisement, Watch session, live broker, AI cache, cue audio session, diagnostics sampler.
    ///
    /// Voice conversation lifecycle is INDEPENDENT of workout
    /// lifecycle. The recorder never starts voice (the user opens
    /// it manually via the chat mic button), so it shouldn't stop
    /// it either. Tearing voice down here would cut the user off
    /// mid-sentence while they debrief the workout. The user
    /// closes voice when they're done.
    func tearDownLiveWorkoutServices() {
        ticker.stopTicker()
        startedLocation?.stopTracking()
        pedometer.stop()
        // Stop the BLE peripheral advertisement so we don't continue to
        // appear as a sensor for trainer apps after the workout ends.
        services.zwiftPeripheralBroadcaster.stopBroadcasting()
        // End the Watch's parallel HKWorkoutSession so the ring on the wrist
        // closes (no duplicate workout — the Watch never finalises a
        // standalone HKWorkout; the phone writes the canonical one).
        watchBridge.stopWatchWorkoutSession()
        // Clear the live-workout broker so the AI context no longer includes
        // stale "you're still running" state after the workout ends. Its last
        // snapshot is kept first for the session's `aiContext`.
        let broker = services.liveWorkoutBroker
        lifecycle.liveSnapshotAtStop = broker.currentSnapshot()
        broker.clear()
        releaseWorkoutCueAudioAndDiagnostics()
    }

    /// Leave the audio session inactive once the workout is over: with no cue
    /// speaking it is deactivated now, unless a voice chat or the breathing
    /// guide still holds it; a cue still speaking deactivates it when it
    /// finishes. Then stop the diagnostics sampler started in `start()` so it
    /// doesn't keep sampling memory in the foreground app indefinitely.
    private func releaseWorkoutCueAudioAndDiagnostics() {
        services.backgroundAudioManager.stopBackgroundAudio()
        services.systemDiagnosticsManager.stopSamplingAfterRecording(for: .workout)
    }

    /// stop() — RR snapshot: streaming buffer + Watch-routed merge (sorted by t_ms).
    ///
    /// Snapshots the RR buffer for analysis WITHOUT stopping the Polar
    /// stream. Calling stopStreaming() here makes the detached HRR capture
    /// Tier 1 fail its `isStreaming` check, which leaves the "Heart Rate
    /// Recovery" card at "capturing…" indefinitely on strap-only sessions.
    /// Streaming stays alive across the 60-s HRR window and only stops at
    /// the very end of the capture task.
    ///
    /// Watch and none sources never started a stream; the snapshot is skipped.
    ///
    /// Also merges in any RR samples that arrived via the
    /// Watch direct-strap fallback path (`capture.watchRouted.points`), sorted by
    /// t_ms so a workout that bounced between iPhone-paired and Watch-routed
    /// strap connections still produces a single coherent RR series.
    func snapshotAndMergeRRBuffers() -> [RRPoint] {
        let merged = WorkoutRRMerge.merged(
            source: lifecycle.activeHRSource,
            streaming: core.strapStream.streamedRRPoints,
            watchRouted: capture.watchRouted.points
        )
        if !capture.watchRouted.points.isEmpty {
            debugLog("[Recorder.finalize] merged \(capture.watchRouted.points.count) Watch-routed RR points (total now \(merged.count))")
        }
        return merged
    }

    /// stop() — cancels the HR subscription and clears the strap notice.
    func cancelStrapSubscriptionsAfterStop() {
        ticker.stopObservingHeartRate()
        lifecycle.strapNotice = nil
    }

    /// stop() — charges the strap battery-usage counter with this workout's elapsed hours (strap source only).
    func chargeStrapBatteryUsage() async {
        // Charge the strap's battery-usage counter with this workout's
        // elapsed time. Only when the workout actually used the strap —
        // .watch / .none sources don't drain the H10. Captured before the
        // reset below so the value isn't lost.
        if lifecycle.activeHRSource == .strap {
            let workoutHoursForBattery = Double(lifecycle.elapsedSeconds) / 3600.0
            await MainActor.run {
                core.strapBattery.recordRecordingHours(workoutHoursForBattery)
            }
        }
    }

    /// stop() — archives the GPS track as a breadcrumb trail for GPS sports.
    func archiveBreadcrumbTrailIfNeeded(finished: HRVSession) {
        // Auto-archive the workout's GPS track as a
        // breadcrumb trail BEFORE the location manager is reset. The
        // user can later say "lead me back to where I parked for my
        // morning run" and the AI's `directions.routeTo origin` will
        // find the workout's start fix even if Get Me Back was never
        // explicitly engaged. Sport-name labelled, dated. Indoor
        // workouts (no GPS) skip this — empty track produces nothing
        // useful.
        if let sport = finished.workoutMetadata?.sport,
           sport.usesGPS {
            aiContext.archiveWorkoutTrackAsBreadcrumbTrail(
                track: location.track,
                sport: sport,
                start: finished.startDate,
                sessionId: finished.id
            )
        }
    }

    /// stop() — clears per-workout recorder state after finalize.
    func resetRecorderStateAfterStop() {
        lifecycle.currentSession = nil
        lifecycle.sessionStartDate = nil
        lifecycle.elapsedSeconds = 0
        workoutHR.reset()
        motion.reset()
        capture.lastIngestedPointCount = 0
        startedLocation?.reset()
        pedometer.reset()
        lifecycle.targetZone = nil
        intervalController.clear()
    }

    /// stop() — post-workout foot-pod disconnect (strap stays up for HRR).
    func disconnectFootPodPostWorkout() {
        // Secondary-sensor cleanup: the foot pod goes after the exercise,
        // the strap stays for HRR. Footpod doesn't participate in HRR
        // (cadence + power are session-only), so we drop it the moment
        // recording phase is `.finished`. The strap stays connected
        // through the HRR window — the detached HRR-capture task
        // below tears it down when the +120 s window completes.
        // The recorder's own foot-pod manager (injected at init), the one
        // the workout read from.
        services.concept2Manager.holdLinkForWorkout(false)
        footPod.holdLinkForWorkout(false)
        if footPod.connectionState == .connected || footPod.connectionState == .connecting {
            debugLog("[Recorder.stop] step=footpod.disconnect (post-workout)")
            footPod.disconnect()
        }
    }

    /// A heart-rate recovery capture started at Stop, and what its write-back
    /// needs once the workout is saved.
    struct HRRCaptureRun: Sendable {
        let stopDate: Date
        /// Nil when there was no rate at Stop: no capture ran, and the
        /// samples resolve to none.
        let reference: HRRReference?
        /// The capture, measured from the rate at Stop
        /// (`HRRCaptureService.captureHRR`); nil when it read nothing and an
        /// Apple Health tier went unanswered.
        let samples: Task<[HRRSample]?, Never>
        /// Nil when the workout's heart rate did not come from the strap;
        /// otherwise released once the samples are in.
        let strap: StrapAfterHRR?
    }

    /// stop() — builds the HRR capture service and starts the detached capture
    /// at Stop, before the save; `launchHRRRearchive` writes what it captures
    /// to the saved workout.
    ///
    /// The capture is timed from the stop, not from the save: a save that
    /// waits on the strap's own recording would otherwise start the capture
    /// past its +60 s target, and the reading would be lost.
    ///
    /// Captures at +60s AND +120s — the clinical HRR literature values
    /// BOTH markers (1-min drop is autonomic reactivation; 2-min drop
    /// indicates broader recovery).
    ///
    /// Priority is `.userInitiated` rather than `.background`. Background
    /// tasks get aggressively throttled / suspended for 60-120 s
    /// waits, which makes HRR capture silently fail whenever iOS
    /// decides to deprioritise it (user-visible as "no signal" in
    /// the summary even when the strap was clearly still producing
    /// beats). `.userInitiated` tells the scheduler this work
    /// directly maps to a user-visible number they're waiting for.
    ///
    /// The strap's tier reads only this workout's own stream (the start it
    /// recorded, `ownedStrapStreamStart`): a Watch workout has none, and a
    /// stream started since (the next workout, a quick reading) is another
    /// session's heart rate, not this one's recovery.
    ///
    /// `endHR` is the rate at Stop and whether it was the Watch's wrist HR;
    /// the reference the drops are shown from is fixed here
    /// (`hrrReference(baseline:stopHR:stopFromWatch:samples:wristOffsets:)`,
    /// `[HRRSample].measured(from:)`). With no rate at Stop no capture runs:
    /// the run has no reference and its samples resolve to none, which the
    /// write-back still stores so the card leaves "capturing…".
    func startHRRCapture(stopDate: Date, endHR: (hr: Int?, fromWatch: Bool)) -> HRRCaptureRun {
        markHRRCapturing(stopDate: stopDate)
        let ownStreamStart = lifecycle.activeHRSource == .strap ? lifecycle.ownedStrapStreamStart : nil
        let strap = lifecycle.activeHRSource == .strap
            ? StrapAfterHRR(stream: core.strapStream, recording: core.strapRecording, discovery: core.strapDiscovery, streamStart: ownStreamStart) : nil
        guard let stopHR = endHR.hr else {
            debugLog("[Recorder.stop] no rate at Stop — heart-rate recovery capture skipped")
            return HRRCaptureRun(stopDate: stopDate, reference: nil, samples: Task { [] }, strap: strap)
        }
        let reference = Self.hrrReference(
            stopHR: stopHR, stopFromWatch: endHR.fromWatch,
            samples: capture.workoutSamples, wristOffsets: capture.wristHROffsets
        )
        let captureService = makeHRRCaptureService(ownStreamStart: ownStreamStart)
        let samples = Task.detached(priority: .userInitiated) {
            await captureService.captureHRR(stopDate: stopDate, stopHR: stopHR)
        }
        return HRRCaptureRun(stopDate: stopDate, reference: reference, samples: samples, strap: strap)
    }

    /// The capture service for this workout's recovery window
    /// (`HRRSample.captureWindowSec`).
    private func makeHRRCaptureService(ownStreamStart: Date?) -> HRRCaptureService {
        HRRCaptureService(
            strapLink: core.strapLink, strapStream: core.strapStream,
            ownStreamStart: ownStreamStart,
            access: core.healthAccess,
            heartRate: core.heartRate,
            captureWindowSec: HRRSample.captureWindowSec
        )
    }

    /// stop() — records that the stopping workout's recovery capture is
    /// running, for the summary card and Flo (`WorkoutLifecycle.hrrCaptures`).
    /// The write-back sets the terminal state on every exit.
    private func markHRRCapturing(stopDate: Date) {
        guard let id = lifecycle.currentSession?.id else { return }
        lifecycle.hrrCaptures[id] = .capturing(stopDate: stopDate)
    }

    /// The write-back's terminal state for the capture of `sessionId`.
    @MainActor
    func settleHRRCapture(_ state: HRRCaptureState, sessionId: UUID) {
        lifecycle.hrrCaptures[sessionId] = state
    }

    /// stop() — once the workout is saved, waits for the capture started at
    /// Stop and writes it back (body in `rearchiveCapturedHRR`). The sheet is
    /// already showing the summary; when the samples arrive they are written
    /// to the archive so the numbers appear on next view refresh. If the user
    /// dismisses the summary before HRR completes, the data is still written
    /// to history.
    func launchHRRRearchive(_ run: HRRCaptureRun, finished: HRVSession) {
        let sessionId = finished.id
        let archive = core.archive
        Task.detached(priority: .userInitiated) {
            await self.rearchiveCapturedHRR(run, archive: archive, sessionId: sessionId)
        }
    }

    /// stop() — once the workout is saved, writes its active energy when the
    /// weight in effect on its date is known (`WorkoutEnergyWriteBack`). End
    /// does not wait on it; the views refresh when it writes.
    func launchActiveEnergyWriteBack(finished: HRVSession) {
        let job = WorkoutEnergyWriteBack.job(for: finished, settings: settingsProvider())
        let reader = core.bodyMass
        let archive = core.archive
        let recordingCore = core
        Task(priority: .utility) {
            guard await WorkoutEnergyWriteBack.run(job, readAppleHealth: { await reader.bodyMassHistory() }, archive: archive) else { return }
            recordingCore.notifyArchiveChanged()
        }
    }

    /// stop() — body of the detached HRR write-back: wait for the capture,
    /// measure it from the workout's reference, tear down the strap stream,
    /// re-archive with hrrSamples, fire the voice interjection + optional
    /// Coach Report.
    ///
    /// The write-back happens even when capture produced an empty array —
    /// that tells the UI "we tried and got nothing". An empty array is a
    /// meaningful signal (strap disconnected in the window, or no Watch HR
    /// samples for the minute after stop). A capture that came back nil (an
    /// Apple Health read failed or timed out, and nothing was read) is not
    /// written: the samples stay missing, as for a capture that never ran,
    /// and the card says Apple Health didn't answer. Every exit sets the
    /// capture's terminal state (`WorkoutLifecycle.hrrCaptures`) before any
    /// further guard, so none is left capturing. When the archive copy
    /// cannot take them (the update throws, or the session is not in the
    /// archive) the samples still reach the summary on screen
    /// (`showUnsavedHRR`), so the card never stays on "capturing…".
    nonisolated func rearchiveCapturedHRR(
        _ run: HRRCaptureRun,
        archive: SessionArchive,
        sessionId: UUID
    ) async {
        let captured = await run.samples.value
        let nextStart = await MainActor.run { self.startOfWorkout(after: sessionId) }
        if let strap = run.strap {
            await releaseStrapAfterHRR(strap)
        }
        guard let samples = Self.hrrSamplesToWrite(captured, run: run, before: nextStart) else {
            await MainActor.run { self.settleHRRCapture(.healthUnanswered, sessionId: sessionId) }
            await finishWithoutHRR(archive: archive, sessionId: sessionId)
            return
        }
        guard let finalSession = Self.rearchiveLoggingFailure(samples, archive: archive, sessionId: sessionId) else {
            await MainActor.run { self.showUnsavedHRR(samples, sessionId: sessionId) }
            return
        }
        await MainActor.run {
            self.settleHRRCapture(.stored, sessionId: sessionId)
            self.announceHRRAndStageReport(samples: samples, finalSession: finalSession)
        }
        debugLog("[WorkoutRecorder] HRR capture complete: \(samples.count) samples")
    }

    /// A capture that read nothing while Apple Health did not answer: no
    /// samples are written, and the saved workout still gets the steps that
    /// follow the write-back (the Coach Report), with no HRR to speak.
    nonisolated private func finishWithoutHRR(archive: SessionArchive, sessionId: UUID) async {
        debugLog("[WorkoutRecorder] HRR capture read nothing and Apple Health did not answer — left unsaved, not stored as empty", level: .warning)
        guard archive.store.exists(sessionId), let saved = archive.retrieveOrLog(sessionId) else { return }
        await MainActor.run { self.announceHRRAndStageReport(samples: [], finalSession: saved) }
    }

    /// The start of a workout begun after `sessionId` stopped, recording or
    /// already finished; nil when none has.
    @MainActor
    func startOfWorkout(after sessionId: UUID) -> Date? {
        let later = [lifecycle.currentSession, lifecycle.finishedSession].compactMap { $0 }
        return later.first { $0.id != sessionId }?.startDate
    }

    /// What the write-back stores: the capture's samples taken before the
    /// next workout began, measured from the workout's reference; nil for a
    /// capture that came back nil (it read nothing and an Apple Health tier
    /// went unanswered), which is not written. A run with no reference (no
    /// rate at Stop) captured nothing, and writes none.
    nonisolated static func hrrSamplesToWrite(_ captured: [HRRSample]?, run: HRRCaptureRun, before nextStart: Date?) -> [HRRSample]? {
        guard let captured else { return nil }
        guard let reference = run.reference else { return [] }
        return hrrSamples(captured, stopDate: run.stopDate, before: nextStart).measured(from: reference)
    }

    /// The samples taken before the next workout began. The Watch's heart
    /// rate in the minutes after a Stop is the next workout's exertion once
    /// that workout has started, not this one's recovery.
    nonisolated static func hrrSamples(_ samples: [HRRSample], stopDate: Date, before nextStart: Date?) -> [HRRSample] {
        guard let nextStart else { return samples }
        return samples.filter { stopDate.addingTimeInterval(TimeInterval($0.offsetSec)) < nextStart }
    }

    /// What the HRR capture lets go of once its window closes: the strap
    /// workout's own stream (by the start it recorded), and the link when
    /// nothing else uses it.
    struct StrapAfterHRR: Sendable {
        let stream: StrapStreamSession
        let recording: StrapRecordingState
        let discovery: StrapDiscoveryCoordinator
        let streamStart: Date?
    }

    /// `rearchiveWithHRR` with each way it can come back empty logged: nil
    /// when the update threw or the session is not in the archive.
    nonisolated private static func rearchiveLoggingFailure(
        _ samples: [HRRSample],
        archive: SessionArchive,
        sessionId: UUID
    ) -> HRVSession? {
        do {
            guard let updated = try rearchiveWithHRR(samples, archive: archive, sessionId: sessionId) else {
                debugLog("[WorkoutRecorder] HRR capture complete but the session is not in the archive — shown, not saved")
                return nil
            }
            return updated
        } catch {
            debugLog("[WorkoutRecorder] HRR post-archive update failed: \(error)", level: .warning)
            return nil
        }
    }

    /// HRR samples the archive did not take still reach the summary, if it
    /// is still showing this session, and the copy kept for a save retry.
    @MainActor
    private func showUnsavedHRR(_ samples: [HRRSample], sessionId: UUID) {
        settleHRRCapture(.notStored, sessionId: sessionId)
        session.keepHRRSamples(samples, for: sessionId)
        guard var shown = lifecycle.finishedSession, shown.id == sessionId else { return }
        shown.workoutMetadata?.hrrSamples = samples
        lifecycle.finishedSession = shown
    }

    /// The session is re-bound to a `let` before it leaves here so Swift 6
    /// strict concurrency doesn't warn about a `var` being captured by the
    /// MainActor hop closure — `HRVSession` is a Codable value type, so the
    /// rebind is a plain copy.
    nonisolated private static func rearchiveWithHRR(
        _ samples: [HRRSample],
        archive: SessionArchive,
        sessionId: UUID
    ) throws -> HRVSession? {
        guard archive.store.exists(sessionId) else { return nil }
        var updated: HRVSession?
        // In place, under the archive lock, so the Health export stamp
        // written meanwhile on another thread is kept.
        try archive.update(sessionId) {
            $0.workoutMetadata?.hrrSamples = samples
            updated = $0
        }
        return updated
    }

    /// Now that HRR capture is done, finally tear down the strap
    /// stream. Doing it here (rather than at stop()) is what makes
    /// Tier 1 actually work — the capture loop needs
    /// `strapStream.isStreaming == true` to sample HR at +60s / +120s.
    ///
    /// The strap's BLE connection is released
    /// now that HRR is captured, even if voice chat is going. The
    /// chat continues without live HR (the AI handles
    /// "no current HR" gracefully via the missingReason
    /// envelope on `workout.live.hr.current`), and the
    /// user's strap battery stops draining. They can
    /// re-pair next session via the auto-reconnect at
    /// workout start.
    ///
    /// Not when another workout has started inside the capture window: that
    /// workout's session is the one buffering now, and stopping it here would
    /// end its heart rate a couple of minutes in. Nor when the live stream is
    /// not this workout's (its start differs from `workoutStreamStart`): a
    /// second workout that started and already finished inside the window is
    /// in its own HRR capture, and an RRCollector overnight or quick reading
    /// started meanwhile is buffering on the same manager.
    ///
    /// The link is released only when nothing else uses the strap
    /// (`StrapStreamSession.mayReleaseLink`): a strap-only recording or a
    /// download started after the summary was dismissed needs it, and a
    /// recording whose stop was never confirmed still has to be stopped.
    @MainActor
    func releaseStrapAfterHRR(_ strap: StrapAfterHRR) {
        guard lifecycle.phase != .recording, lifecycle.phase != .finalizing else {
            debugLog("[WorkoutRecorder] HRR window closed during a new workout — leaving the strap session running")
            return
        }
        if strap.stream.isBuffering(startedAt: strap.streamStart) { _ = strap.stream.stopStreaming() }
        guard strap.stream.mayReleaseLink(after: strap.streamStart, recording: strap.recording) else {
            debugLog("[WorkoutRecorder] HRR window closed while another session uses the strap, leaving it linked")
            return
        }
        strap.discovery.disconnect()
    }

    /// Auto-interject the HRR summary when the capture window
    /// closes, then stage the auto Coach Report.
    ///
    /// A second workout can start, and even finish, inside the 120 s capture
    /// window. The summary on screen is replaced only when it is this
    /// session's, and the result is not spoken over another workout.
    @MainActor
    private func announceHRRAndStageReport(samples: [HRRSample], finalSession: HRVSession) {
        let summaryShowsThisSession = lifecycle.finishedSession?.id == finalSession.id
        if summaryShowsThisSession { lifecycle.finishedSession = finalSession }
        let anotherWorkoutOwnsTheScreen = lifecycle.phase == .recording || lifecycle.phase == .finalizing
            || (lifecycle.finishedSession != nil && !summaryShowsThisSession)
        if !anotherWorkoutOwnsTheScreen { speakHRRInterjection(samples: samples) }
        // Auto Coach Report. With HRR in
        // the session, generate the comprehensive Markdown
        // report and stage an email draft. The chat tab's
        // existing email-bridge sheet picks it up; for
        // users not on the chat tab, the EmuquApp
        // root observer also catches it. The toggle gates the
        // auto-fire; on-demand generation from the post-summary
        // button always works regardless. With the AI Assistant off the
        // Coach Report does not run, as that switch's description says.
        let settings = settingsProvider()
        guard settings.enableAutoCoachReport, settings.enableAIAssistant else { return }
        Self.scheduleCoachReportEmail(for: finalSession, settings: settingsProvider(), services: services)
    }

    /// Voice path enqueues if chat is busy (the trigger queue). Skipped
    /// when we got nothing — silence is more honest than narrating an empty
    /// result.
    ///
    /// Bake the ACTUAL HRR numbers into the prompt
    /// instead of telling the model to fetch them. This
    /// interjection runs through the voice controller's
    /// single-turn path (startAIInterjectionStream), which by
    /// design IGNORES tool calls AND gets an empty context
    /// snapshot once the session has ended — the
    /// contextSnapshotProvider keys off `currentSession`, which
    /// stop() cleared ~60–120 s earlier. A "look it up via
    /// the workout.most_recent + session.* tools" wording leaves
    /// the model with no way to see the value, so it announces "no
    /// data" even when Tier-1 capture succeeded. Pass the figures inline;
    /// no lookup. The prompt is worded per provider
    /// (`hrrInterjectionPrompt(shown:sharing:)`).
    @MainActor
    private func speakHRRInterjection(samples: [HRRSample]) {
        let shown = samples.shown(from: settingsProvider().hrrBaseline)
        guard shown.bestAtOneMinute != nil else { return }
        conversation.speakAIResponse(to: CoachPrompt(wordedFor: { Self.hrrInterjectionPrompt(shown: shown, sharing: $0) }))
    }

    /// The spoken HRR prompt for a provider with `sharing`. A provider that
    /// may train on what it receives (`HealthDataSharing`) hears only the
    /// samples the strap measured: Apple Watch and HealthKit-computed ones
    /// come from Apple Health. Nil with no one-minute sample left, when the
    /// scripted fallback is said instead.
    nonisolated static func hrrInterjectionPrompt(shown: [HRRSample], sharing: HealthDataSharing) -> String? {
        let quoted = sharing.withholdsAppleHealth ? shown.filter { $0.provenance == .strap } : shown
        return quoted.bestAtOneMinute.map { hrrInterjectionPrompt(samples: quoted, one: $0) }
    }

    /// The prompt for the spoken HRR line. Apple's own one-minute value
    /// carries no heart rate the app measured, so none is quoted with it. A
    /// drop shown from the workout's peak is said as a drop from the peak and
    /// never graded: no band was set on it (register `hrr-from-session-peak`).
    nonisolated static func hrrInterjectionPrompt(samples: [HRRSample], one: HRRSample) -> String {
        let twoClause = samples.recoveryAtTwoMinutes.map { " By 2 minutes it had \(heartRateChange($0.shownDrop))." } ?? ""
        let fromPeak = one.measuredFrom == .peak
        let reference = fromPeak
            ? "from \(one.referenceHR) bpm, the highest heart rate of the workout, as the user chose in Settings"
            : "from \(one.referenceHR) bpm when the workout ended"
        let measured = one.provenance == .healthKitComputed
            ? "(\(reference), as Apple Health computed it)" : "(\(reference), down to \(one.hr) bpm)"
        let peakSay = "Speak ONE short, natural sentence saying how far the heart rate fell from the workout's peak in the first minute."
        let peakLimit = "Don't call it strong, weak, normal, low or good, and don't compare it with the 12 bpm guideline, which is measured from the heart rate at Stop; compare it only with the user's other drops measured from peak if you already know them."
        let peakAsk = "\(peakSay) \(peakLimit)"
        let stopAsk = "Speak ONE short, natural coaching sentence about the 1-minute drop and what it suggests about today's autonomic recovery — a bigger drop means better recovery. Only compare to the user's typical HRR if you already know it; never invent a baseline."
        let ask: String = fromPeak ? peakAsk : stopAsk
        let opening = "The post-workout heart-rate recovery window just finished. In the first minute the heart rate \(heartRateChange(one.shownDrop)) \(measured).\(twoClause)"
        return "\(opening) \(ask) Don't recite the raw numbers like a robot."
    }

    /// A recovery drop in words: a heart rate above its reference rose, so
    /// a negative drop is never said as one.
    nonisolated static func heartRateChange(_ drop: Int) -> String {
        drop >= 0 ? "dropped \(drop) bpm" : "rose \(-drop) bpm"
    }
}
