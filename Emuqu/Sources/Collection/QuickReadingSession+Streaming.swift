import AudioToolbox
import Foundation
import UIKit

// MARK: - Streaming Mode (Quick Readings)

extension QuickReadingSession {
    // MARK: - Sound Constants

    /// System sound ID for the "received message" chime (standard iOS notification sound)
    static let kCompletionSoundID: SystemSoundID = 1007

    /// Fewest beats a quick reading is analysed on; the streaming
    /// verification checks the same number, and the insufficient-data
    /// message quotes it.
    nonisolated static let minimumQuickReadingBeats = 120

    /// How long a reading that reached its target may run on to collect
    /// that minimum: a 2-minute reading below 60 bpm holds fewer than 120
    /// beats, and a minute more covers a heart rate down to 40 bpm.
    private static let maxQuickReadingExtensionSeconds = 60

    /// Start a streaming session for quick HRV reading
    ///
    /// Refused while a night is paused or being ended: that night owns the
    /// current session and the recording phase until it is resumed, finished
    /// or saved.
    /// - Parameter durationSeconds: Target duration (180 for 3min, 300 for 5min)
    @MainActor
    func startStreamingSession(durationSeconds: Int = 180) throws {
        try strapGuards.requireConnectedWithNoNightHeld(starting: "a quick reading")
        guard !strapStream.isStreaming, !strapRecorder.device.isRecordingOnDevice else {
            throw RRCollector.CollectorError.alreadyRecording
        }
        // Capture device provenance for streaming mode
        let session = HRVSession(sessionType: .quick, deviceProvenance: DeviceProvenance.current(
            deviceId: strapRecorder.linkState.connectedDeviceId ?? "unknown",
            deviceModel: strapRecorder.linkState.connectedDeviceType?.displayName ?? "Polar device",
            deviceType: strapRecorder.linkState.connectedDeviceType,
            firmwareVersion: nil,
            recordingMode: .streaming
        ))
        try strapStream.startStreaming()
        resetStateForQuickStreaming(session, durationSeconds: durationSeconds)
        // Persist recording state so crash recovery can find this session
        recordingStore.persist(sessionId: session.id, startTime: Date(), sessionType: .quick)
        debugLog("[RRCollector] Started streaming session: target=\(durationSeconds)s (\(durationSeconds / 60)min)")
        // Start countdown timer - runs on main thread for UI updates
        startStreamingTimer()
    }

    @MainActor
    private func resetStateForQuickStreaming(_ session: HRVSession, durationSeconds: Int) {
        sessionState.currentSession = session
        sessionState.collectedPoints = []
        streamingLifecycle.sessionStartTime = Date()
        streamingLifecycle.isStreamingMode = true
        sessionState.recordingPhase = .streaming(targetSeconds: durationSeconds)
        streamingLifecycle.streamingTargetSeconds = durationSeconds
        streamingLifecycle.streamingElapsedSeconds = 0
        sessionState.isCollecting = true
        streamingLifecycle.pausedBeatCount = 0
    }

    /// Start the streaming countdown timer.
    ///
    /// 0.25s tolerance lets iOS coalesce this timer with other 1Hz work.
    /// The display only shows seconds, so ±0.25s is invisible to the user
    /// but meaningfully reduces CPU wakeups during overnight recording.
    func startStreamingTimer() {
        streamingLifecycle.streamingTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.streamingCountdownTick()
            }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        streamingLifecycle.streamingTimer = timer
    }

    /// One 1 Hz tick of the quick-capture countdown. The guard is thread
    /// safety: streaming may have been stopped while the Task was pending.
    /// The elapsed time is the wall clock's (`streamingElapsedNow`), so a
    /// reading the app was suspended through still ends at its target.
    @MainActor
    private func streamingCountdownTick() {
        guard streamingLifecycle.isStreamingMode, streamingLifecycle.streamingTimer != nil else { return }
        streamingLifecycle.streamingElapsedSeconds = streamingLifecycle.streamingElapsedNow
        if let session = sessionState.currentSession {
            runQuickStreamingBackup(session: session)
        }
        guard quickReadingComplete() else { return }
        debugLog("[RRCollector] Streaming complete: elapsed=\(streamingLifecycle.streamingElapsedSeconds)s, target=\(streamingLifecycle.streamingTargetSeconds)s")
        streamingLifecycle.streamingTimer?.invalidate()
        streamingLifecycle.streamingTimer = nil
        // Play completion sound and vibrate (works even in silent mode)
        playCompletionAlert()
        // Notify that streaming is complete (UI should call stopStreamingSession)
        streamingLifecycle.onStreamingComplete?()
    }

    /// The target is reached and the reading holds the minimum beats, or has
    /// run on as long as it may for them.
    @MainActor
    private func quickReadingComplete() -> Bool {
        let elapsed = streamingLifecycle.streamingElapsedSeconds
        let target = streamingLifecycle.streamingTargetSeconds
        guard elapsed >= target else { return false }
        return strapStream.streamedRRPoints.count >= Self.minimumQuickReadingBeats
            || elapsed >= target + Self.maxQuickReadingExtensionSeconds
    }

    /// Incremental backup every ~60 seconds (same as overnight streaming),
    /// pushed to iCloud on success (throttled internally to every 5 min).
    @MainActor
    private func runQuickStreamingBackup(session: HRVSession) {
        let buffer = strapStream.streamedRRPoints
        let deviceId = strapRecorder.linkState.connectedDeviceId
        let didBackup = rawBackup.incrementalBackup(
            points: buffer, sessionId: session.id, deviceId: deviceId, captureDate: session.startDate
        )
        guard didBackup else { return }
        let sessionId = session.id
        let cloudSyncManager = self.cloudSyncManager
        Task(priority: .utility) {
            await cloudSyncManager.uploadLiveBackup(sessionId: sessionId, points: buffer, recordingStart: session.startDate, deviceId: deviceId)
        }
    }

    /// Play completion sound and haptic feedback
    func playCompletionAlert() {
        // Haptic feedback - works in silent mode
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)

        // Also trigger a heavier impact for more noticeable vibration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let impact = UIImpactFeedbackGenerator(style: .heavy)
            impact.impactOccurred()
        }

        // Play system sound (respects silent mode for sound, but we mainly want vibration)
        AudioServicesPlaySystemSound(Self.kCompletionSoundID)

        // Also play alert sound that works even in silent mode
        AudioServicesPlayAlertSound(kSystemSoundID_Vibrate)
    }

    /// Stop streaming session and analyze.
    ///
    /// Safety: if this is an overnight streaming session, route to the proper
    /// overnight flow instead.
    ///
    /// The backup and analysis that follow the stop publish the reading when
    /// they are done, so the stop holds the recorder over them and no
    /// recording starts under them (`SessionState.RecorderClaim`).
    func stopStreamingSession() async -> HRVSession? {
        guard streamingLifecycle.isStreamingMode else { return nil }
        if streamingLifecycle.isOvernightStreaming {
            debugLog("[RRCollector] ⚠️ stopStreamingSession() called during overnight streaming - redirecting to stopOvernightStreaming()", level: .warning)
            return await overnightStreaming.stopOvernightStreaming()
        }
        let claim = sessionState.claimRecorder()
        defer { sessionState.releaseRecorder(claim) }
        return await stopQuickReading()
    }

    private func stopQuickReading() async -> HRVSession {
        streamingLifecycle.stopStreamingTimer()
        streamingLifecycle.isStreamingMode = false
        let baseSession = sessionState.currentSession ?? HRVSession()
        let elapsedHoursForBattery = streamingLifecycle.streamingHoursForBattery
        let rrPoints = strapStream.stopStreaming()
        await publishQuickStreamingStopped(rrPoints: rrPoints, elapsedHours: elapsedHoursForBattery)
        await overnightStreaming.backupStreamingData(rrPoints, sessionId: baseSession.id, startDate: baseSession.startDate)
        // A slow heart's 2-minute reading ran on until it had these (see
        // `quickReadingComplete`); one stopped early can still fall short.
        guard rrPoints.count >= Self.minimumQuickReadingBeats else {
            let failed = await handleInsufficientStreamingData(baseSession: baseSession)
            disconnectVeritySenseAfterQuickSession()
            return failed
        }
        return await finalizeQuickStreamingSession(rrPoints: rrPoints, baseSession: baseSession)
    }

    private func finalizeQuickStreamingSession(rrPoints: [RRPoint], baseSession: HRVSession) async -> HRVSession {
        let finalSession = await analyzeStreamingData(rrPoints: rrPoints, baseSession: baseSession)
        await archiveAndFinalizeStreamingSession(finalSession)
        disconnectVeritySenseAfterQuickSession()
        return finalSession
    }

    /// Auto-disconnect Verity Sense to prevent battery drain. The reading
    /// stopped its stream before its analysis; a session started on the
    /// sensor since (a workout, another reading) keeps it
    /// (`StrapStreamSession.mayReleaseLink`).
    func disconnectVeritySenseAfterQuickSession() {
        guard strapRecorder.linkState.connectedDeviceType == .veritySense,
              strapStream.mayReleaseLink(after: nil, recording: strapRecorder.device) else { return }
        debugLog("[RRCollector] Auto-disconnecting Verity Sense after session end")
        strapRecorder.discovery.disconnect()
    }

    private func publishQuickStreamingStopped(rrPoints: [RRPoint], elapsedHours: Double) async {
        await MainActor.run {
            deviceStatus.isStreaming = false
            sessionState.recordingPhase = .analyzing
            sessionState.isCollecting = false
            sessionState.collectedPoints = rrPoints
            streamingLifecycle.streamingElapsedSeconds = 0
            strapBattery.recordRecordingHours(elapsedHours)
        }
    }

    // MARK: - Stop Streaming Helpers

    /// Returns a failed session when not enough beats were captured, and ends
    /// the recording the way every other stop does: the crash-recovery marker
    /// is cleared (a short or cancelled reading is not an interrupted session)
    /// and the recorder goes back to idle. The beats stay in the raw backup.
    private func handleInsufficientStreamingData(baseSession: HRVSession) async -> HRVSession {
        let failedSession = HRVSession(
            id: baseSession.id,
            startDate: baseSession.startDate,
            endDate: Date(),
            state: .failed,
            sessionType: baseSession.sessionType,
            rrSeries: nil,
            analysisResult: nil,
            artifactFlags: nil
        )
        recordingStore.clear(ifItIs: baseSession.id)
        await MainActor.run {
            sessionState.currentSession = failedSession
            sessionState.lastError = RRCollector.CollectorError.insufficientData
            streamingLifecycle.sessionStartTime = nil
            sessionState.recordingPhase = .idle
        }
        return failedSession
    }

    /// Runs artifact detection, HRV analysis and verification on quick-streaming
    /// data. Overnight streaming never reaches here (`stopStreamingSession`
    /// routes it to `stopOvernightStreaming`), and a quick reading carries no
    /// recovery score: a spot check mid-walk is not morning physiology. The
    /// analysis result is still kept so the user can see their HRV at the time.
    private func analyzeStreamingData(rrPoints: [RRPoint], baseSession: HRVSession) async -> HRVSession {
        let series = RRSeries(points: rrPoints, sessionId: baseSession.id, startDate: baseSession.startDate)
        let analyzingSession = publishAnalyzingSession(on: sessionState, baseSession: baseSession, series: series)
        let flags = artifactDetector.detectArtifacts(in: series)
        if settingsManager.settings.enableTrainingLoadIntegration {
            scoring.cacheAnsweredTrainingLoad(await trainingQueries.answeredTrainingLoad(forMorningReading: true, relativeTo: Date()))
        }
        let analysisResult = analysisPipeline.analyzeFullSeries(
            series: series, flags: flags,
            trainingContext: scoring.createTrainingContext(), ansConfig: scoring.ansConfig(for: baseSession)
        )
        var finalSession = HRVSession(
            id: analyzingSession.id, startDate: analyzingSession.startDate, endDate: analyzingSession.endDate,
            state: analysisResult != nil ? .complete : .failed, sessionType: baseSession.sessionType,
            rrSeries: series, analysisResult: analysisResult, artifactFlags: flags
        )
        finalSession.deviceProvenance = baseSession.deviceProvenance
        await publishStreamingResult(finalSession, verifyResult: streamingVerification.verify(series, flags: flags))
        return finalSession
    }

    private func publishStreamingResult(_ finalSession: HRVSession, verifyResult: Verification.Result) async {
        let deviation = baselineTracker.deviation(for: finalSession)
        await MainActor.run {
            sessionState.currentSession = finalSession
            sessionState.verificationResult = verifyResult
            sessionState.recoveryWindow = nil
            sessionState.needsAcceptance = false
            sessionState.baselineDeviation = deviation
            streamingLifecycle.sessionStartTime = nil
            sessionState.recordingPhase = .idle
        }
    }

    /// Archives a completed streaming session and updates baselines. The
    /// recording marker cleared is this reading's own: a workout may have
    /// started, and saved its marker, while the reading was analysed.
    private func archiveAndFinalizeStreamingSession(_ session: HRVSession) async {
        guard session.state == .complete else {
            recordingStore.clear(ifItIs: session.id)
            return
        }
        do {
            try archive.archive(session)
            rawBackup.markAsArchived(session.id)
            recordingStore.clear(ifItIs: session.id)
            baselineTracker.update(with: session, sleepSchedule: settingsManager.settings.sleepSchedule)
            await MainActor.run { archiveSignal.notifyChanged() }
            let cloudSync = cloudSyncManager // read before the hop
            Task { await cloudSync.uploadSession(session) }
        } catch {
            // The reading on screen is not saved: say so. Its recording marker
            // stays, so the next launch offers it from the raw backup.
            debugLog("[RRCollector] Failed to archive streaming session: \(error)", level: .error)
            await MainActor.run { sessionState.lastError = error }
        }
    }
}

/// Show the analysing state while an analysis runs, and hand back the session
/// the analysis is anchored to. Used by the quick-streaming stop path.
@MainActor
func publishAnalyzingSession(on sessionState: SessionState, baseSession: HRVSession, series: RRSeries) -> HRVSession {
    let analyzingSession = HRVSession(
        id: baseSession.id, startDate: baseSession.startDate, endDate: Date(),
        state: .analyzing, sessionType: baseSession.sessionType,
        rrSeries: series, analysisResult: nil, artifactFlags: nil
    )
    sessionState.currentSession = analyzingSession
    return analyzingSession
}
