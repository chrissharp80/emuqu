// The one assembly for downloaded beats: keeping them, merging them with an
// archived night, picking the window, the analysis, and the final scored session
// with its recovery score and acceptance state.

import Foundation

extension DeviceRecordingSession {
    /// Stop, Retry and Recover all end here: the downloaded beats are placed
    /// on the session's clock, backed up before anything else can fail,
    /// merged with an archived night when there is one, analysed with the
    /// night's own sleep (split nights included) and training load, saved for
    /// review, and presented for acceptance.
    func assembleDownloadedSession(_ recording: StrapRecording, placement: DownloadPlacement) async -> HRVSession {
        let devicePoints = recording.points(onClockOf: placement.startDate)
        keepDownloadedBeats(devicePoints, of: recording, placement: placement)
        guard devicePoints.count >= DataSourceSelector.minimumValidBeats else {
            debugLog("[RRCollector] Downloaded recording holds \(devicePoints.count) beats — too few to analyse")
            return await makeFailedSession(from: placement.failedBase, error: RRCollector.CollectorError.insufficientData)
        }
        let merged = mergedWithArchivedNight(devicePoints, placement: placement)
        let series = RRSeries(points: merged.points, sessionId: placement.sessionId, startDate: placement.startDate)
        let session = await analyzeAndAssemble(placement: placement, series: series, summary: merged.summary)
        // A night already in the archive is replaced only on Accept, so
        // Discard leaves it exactly as it was, and sets the downloaded beats
        // aside from every automatic merge (`setAsideDeclinedDownload`).
        if !archive.store.exists(session.id) { morning.archiveForReview(session) }
        return session
    }

    /// The session's backup takes the downloaded beats; one it will not take
    /// (it would replace a larger backup) goes to a rescue backup of its own
    /// (`StrapRecordingState.rescuedBackupId`). The recording goes on the saved
    /// record only once one of them is on disk, so an app killed before then,
    /// or two failed writes, leave the strap's copy recoverable. The backup
    /// that took them is the review's (`SessionState.reviewDownload`), which
    /// a Discard sets aside.
    private func keepDownloadedBeats(_ devicePoints: [RRPoint], of recording: StrapRecording, placement: DownloadPlacement) {
        sessionState.reviewDownload = nil
        guard !devicePoints.isEmpty else { return }
        let backupId: UUID?
        if backupRawData(devicePoints, sessionId: placement.sessionId, startDate: placement.startDate) {
            strapRecorder.device.noteSaved(recording, beatsWritten: devicePoints.count)
            backupId = placement.sessionId
        } else {
            backupId = strapRecorder.device.rescuedBackupId(of: recording)
            if backupId == nil { debugLog("[RRCollector] The downloaded beats are on no backup; the strap keeps its copy", level: .error) }
        }
        sessionState.reviewDownload = backupId.map { SessionState.ReviewDownload(sessionId: placement.sessionId, backupId: $0) }
    }

    /// The device recording is the base; an archived night's beats only fill
    /// its gaps (`DataSourceSelector`).
    private func mergedWithArchivedNight(
        _ devicePoints: [RRPoint], placement: DownloadPlacement
    ) -> (points: [RRPoint], summary: HRVSession.DataSourceSummary) {
        // The archived night's beats count from its own start; the placement
        // clock may start earlier, when the recording began first.
        let archived = placement.existing.map {
            SessionMerger.rebased($0.rrSeries?.points ?? [], from: $0.startDate, onto: placement.startDate)
        } ?? []
        let selection = archived.isEmpty ? nil : DataSourceSelector.selectBestSource(
            streamingPoints: archived, internalPoints: devicePoints,
            sessionId: placement.sessionId, sessionStart: placement.startDate
        )
        let points = selection?.points ?? devicePoints
        debugLog("[RRCollector] Downloaded \(devicePoints.count) beats; archived night held \(archived.count) — using \((selection?.source ?? .internal).rawValue) (\(points.count) beats)")
        return (points, sourceSummary(
            source: (selection?.source ?? .internal).rawValue, devicePoints: devicePoints,
            archivedCount: archived.count, totalCount: points.count, existing: placement.existing
        ))
    }

    private func sourceSummary(
        source: String, devicePoints: [RRPoint], archivedCount: Int, totalCount: Int, existing: HRVSession?
    ) -> HRVSession.DataSourceSummary {
        let deviceCount = devicePoints.count
        let differencePercent: Double? = archivedCount > 0
            ? Double(abs(deviceCount - archivedCount)) / Double(max(deviceCount, archivedCount)) * 100
            : nil
        return HRVSession.DataSourceSummary(
            selectedSource: source, streamingBeats: archivedCount, deviceBeats: deviceCount,
            totalBeats: totalCount, beatDifferencePercent: differencePercent,
            reconnectCount: existing?.dataSourceSummary?.reconnectCount ?? 0,
            deviceModel: existing?.deviceProvenance?.deviceModel ?? strapLink.connectedDeviceType?.displayName
        )
    }

    /// Everything downstream of having a usable RR series: artifact detection,
    /// sleep + training context, window selection, analysis, and assembly.
    private func analyzeAndAssemble(
        placement: DownloadPlacement, series: RRSeries, summary: HRVSession.DataSourceSummary
    ) async -> HRVSession {
        let analyzingSession = await beginAnalyzingSession(placement: placement, series: series)
        let flags = artifactDetector.detectArtifacts(in: series)
        let verifyResult = verification.verify(series, flags: flags)
        let sleepContext = await sleepContextOrUnknown(for: placement, series: series, recordingEnd: analyzingSession.endDate ?? Date())
        await morning.fetchTrainingLoadIfEnabled()
        let windowResult = selectWindow(
            for: analyzingSession, in: series, flags: flags,
            sleepStartMs: sleepContext.sleepStartMs, wakeTimeMs: sleepContext.wakeTimeMs
        )
        let analysis = DeviceAnalysisOutcome(
            result: await runAnalysis(session: analyzingSession, windowResult: windowResult, flags: flags),
            flags: flags, verify: verifyResult, window: windowResult
        )
        return await assembleFinalSession(
            analyzingSession: analyzingSession, placement: placement, series: series,
            outcome: AssemblyOutcome(analysis: analysis, sleepContext: sleepContext, summary: summary)
        )
    }

    /// The night's recovery window, ranked against the baseline its score is
    /// computed against (`SessionScoringContext.scoringBaselineStats(for:)`,
    /// the nights before this one), as the morning route ranks it
    /// (`MorningProcessingService.selectWindow`), so a night downloaded from
    /// the strap gets the window and score it would get from the phone's copy.
    func selectWindow(
        for session: HRVSession, in series: RRSeries, flags: [ArtifactFlags], sleepStartMs: Int64?, wakeTimeMs: Int64?
    ) -> WindowSelector.WindowSelectionResult? {
        windowSelector.findBestWindowWithCapacity(
            in: series, flags: flags, sleepStartMs: sleepStartMs, wakeTimeMs: wakeTimeMs,
            ranking: WindowSelector.Tier1Ranking(baselineStats: scoring.scoringBaselineStats(for: session), night: session)
        )
    }

    /// Publish the analyzing state and hand back the session the analysis runs against.
    /// It ends at the last beat, not at the download, and keeps the device
    /// that recorded it.
    private func beginAnalyzingSession(placement: DownloadPlacement, series: RRSeries) async -> HRVSession {
        let analyzingSession = HRVSession(
            id: placement.sessionId,
            startDate: series.startDate,
            endDate: Self.lastBeatDate(of: series),
            state: .analyzing,
            sessionType: placement.sessionType,
            rrSeries: series,
            analysisResult: nil,
            artifactFlags: nil,
            deviceProvenance: placement.deviceProvenance
        )
        sessionState.currentSession = analyzingSession
        return analyzingSession
    }

    /// When the recording's last beat ended, never later than now. The beats
    /// are on the session's clock (a recording armed after the session began
    /// is shifted later by the gap), so the end counts from the session start,
    /// on the real clock where the beats carry one: an optical recording's
    /// rejected intervals take time but leave no beat (`StrapRecording.endedAt`).
    static func lastBeatDate(of series: RRSeries) -> Date {
        guard let end = series.points.lastBeatEnd(after: series.startDate) else { return Date() }
        return min(end, Date())
    }

    /// Run HRV analysis using the best available window
    func runAnalysis(
        session: HRVSession,
        windowResult: WindowSelector.WindowSelectionResult?,
        flags: [ArtifactFlags]
    ) async -> HRVAnalysisResult? {
        if let windowResult, let recoveryWindow = windowResult.recoveryWindow {
            return await morning.analyze(session, window: recoveryWindow, flags: flags, peakCapacity: windowResult.peakCapacity)
        } else if let windowResult {
            debugLog("[RRCollector] No recovery window (even after fallback) - analyzing full session with peak capacity")
            return await morning.analyze(session, peakCapacity: windowResult.peakCapacity)
        } else {
            debugLog("[RRCollector] No valid windows at all - analyzing full session")
            return await morning.analyze(session)
        }
    }

    /// What the analysis stage produced for one device-recorded session.
    struct DeviceAnalysisOutcome {
        let result: HRVAnalysisResult?
        let flags: [ArtifactFlags]
        let verify: Verification.Result
        let window: WindowSelector.WindowSelectionResult?
    }

    /// Everything the final session is built from besides the beats.
    private struct AssemblyOutcome {
        let analysis: DeviceAnalysisOutcome
        let sleepContext: SleepBoundaryContext
        let summary: HRVSession.DataSourceSummary
    }

    /// Assemble the final session, clamp boundaries, compute deviation, and update UI state
    private func assembleFinalSession(
        analyzingSession: HRVSession, placement: DownloadPlacement, series: RRSeries, outcome: AssemblyOutcome
    ) async -> HRVSession {
        let clamped = SleepBoundaryResolver.clamp(
            sleepStartMs: outcome.sleepContext.sleepStartMs, sleepEndMs: outcome.sleepContext.wakeTimeMs,
            recordingDurationMs: BeatTimeline.endMs(series.points)
        )
        let result = outcome.analysis.result
        var finalSession = HRVSession(
            id: analyzingSession.id, startDate: analyzingSession.startDate, endDate: analyzingSession.endDate,
            state: result != nil ? .complete : .failed, sessionType: placement.sessionType,
            rrSeries: series, analysisResult: result, artifactFlags: outcome.analysis.flags,
            deviceProvenance: placement.deviceProvenance,
            sleepStartMs: clamped.sleepStartMs, sleepEndMs: clamped.sleepEndMs,
            sleepSegments: outcome.sleepContext.sleepSegments, dataSourceSummary: outcome.summary
        )
        carryForwardExistingMetadata(into: &finalSession, from: placement.existing)
        await applyRecoveryScore(to: &finalSession, analysisResult: result)
        await freezeTrainingSnapshot(on: &finalSession)
        await publishAcceptanceState(finalSession, verifyResult: outcome.analysis.verify, windowResult: outcome.analysis.window)
        return finalSession
    }

    /// The recovered session replaces the archived one under the same id, so the
    /// user's own annotations and the night's frozen sleep, vitals and training
    /// snapshots must survive the swap: the score is recomputed from them, and
    /// the training load stays the one frozen at waking.
    private func carryForwardExistingMetadata(into finalSession: inout HRVSession, from existing: HRVSession?) {
        guard let existing else { return }
        finalSession.tags = existing.tags
        finalSession.notes = existing.notes
        finalSession.deviceProvenance = existing.deviceProvenance
        finalSession.linkedSessionIds = existing.linkedSessionIds
        finalSession.sleepSnapshot = existing.sleepSnapshot
        finalSession.sleepUserAdjusted = existing.sleepUserAdjusted
        finalSession.vitalsSnapshot = existing.vitalsSnapshot
        finalSession.trainingSnapshot = existing.trainingSnapshot
    }

    /// Freeze the training snapshot once, as of the night's own end: a
    /// recording recovered days later is not scored against today's load.
    private func freezeTrainingSnapshot(on finalSession: inout HRVSession) async {
        if finalSession.trainingSnapshot == nil {
            let asOf = finalSession.endDate ?? finalSession.startDate
            finalSession.trainingSnapshot = await scoring.createTrainingContextEnsuringFresh(relativeTo: asOf)
        }
        if let frozen = finalSession.trainingSnapshot { finalSession.analysisResult?.trainingContext = frozen }
    }

    /// Persist the snapshots used to score so the
    /// dashboard doesn't re-derive a tier-1 breakdown from nil.
    ///
    /// Overnight sessions only. The scorer fetches
    /// LAST NIGHT's sleep for any session lacking a snapshot, so
    /// freezing it onto a daytime device capture makes that capture
    /// the newest snapshot-bearing session and hijacks the
    /// dashboard sleep chip (`latestWithSleep`) away from the real
    /// overnight session. Same gate the streaming path has
    /// (QuickReadingSession+Streaming.swift).
    private func applyRecoveryScore(to finalSession: inout HRVSession, analysisResult: HRVAnalysisResult?) async {
        guard let result = await morning.computeRecoveryScore(for: finalSession, from: analysisResult) else { return }
        finalSession.recoveryScore = result.score
        finalSession.scoreBreakdown = result.breakdown
        guard finalSession.sessionType == .overnight else { return }
        if let snap = result.sleepSnapshot { finalSession.sleepSnapshot = snap }
        if let v = result.vitalsSnapshot { finalSession.vitalsSnapshot = v }
    }

    private func publishAcceptanceState(
        _ finalSession: HRVSession,
        verifyResult: Verification.Result,
        windowResult: WindowSelector.WindowSelectionResult?
    ) async {
        // The analysis began by putting this night on the recorder
        // (`beginAnalyzingSession`); a session that took it since keeps it.
        guard !sessionState.recorderTaken(since: finalSession.id) else {
            debugLog("[RRCollector] Night \(finalSession.id.uuidString.prefix(8)) analysed after another session took the recorder; it is not put up for review", level: .warning)
            return
        }
        let deviation = baselineTracker.deviation(for: finalSession)
        sessionState.currentSession = finalSession
        sessionState.verificationResult = verifyResult
        sessionState.recoveryWindow = windowResult?.recoveryWindow
        sessionState.needsAcceptance = finalSession.state == .complete
        if finalSession.state == .complete {
            sessionState.recordingPhase = .awaitingAcceptance
        }
        sessionState.baselineDeviation = deviation
        streamingLifecycle.sessionStartTime = nil
        archiveSignal.notifyChanged()
    }
}
