import Foundation

/// A capture session that runs on the strap's own memory rather than streaming
/// to the phone: starting it, stopping it, backing up the raw intervals, and
/// running the analysis that turns them into a scored session.
///
/// Built once by the collector over the parts it uses; it calls the morning
/// pipeline for the analysis, and recovery calls it.
@MainActor
final class DeviceRecordingSession {
    let archive: SessionArchive
    let archiveSignal: ArchiveSignal
    let artifactDetector: ArtifactDetector
    let baselineTracker: BaselineTracker
    /// Apple Health sleep, for the downloaded night's start and boundaries.
    let sleepQueries: SleepHealthQueries
    let strapLink: StrapLinkState
    let strapRecording: StrapRecordingState
    let strapRecorder: StrapRecordingCoordinator
    let rawBackup: RawRRBackup
    let reconciliation: ReconciliationManager
    let recordingStore: RecordingStateStore
    let scoring: SessionScoringContext
    let sessionState: SessionState
    let strapGuards: StrapRecordingGuards
    let streamingLifecycle: StreamingLifecycle
    let verification: Verification
    let windowSelector: WindowSelector
    let morning: MorningSessionPipeline

    init(
        archive: SessionArchive,
        archiveSignal: ArchiveSignal,
        artifactDetector: ArtifactDetector,
        baselineTracker: BaselineTracker,
        sleepQueries: SleepHealthQueries,
        strapLink: StrapLinkState,
        strapRecording: StrapRecordingState,
        strapRecorder: StrapRecordingCoordinator,
        rawBackup: RawRRBackup,
        reconciliation: ReconciliationManager,
        recordingStore: RecordingStateStore,
        scoring: SessionScoringContext,
        sessionState: SessionState,
        strapGuards: StrapRecordingGuards,
        streamingLifecycle: StreamingLifecycle,
        verification: Verification,
        windowSelector: WindowSelector,
        morning: MorningSessionPipeline
    ) {
        self.archive = archive
        self.archiveSignal = archiveSignal
        self.artifactDetector = artifactDetector
        self.baselineTracker = baselineTracker
        self.sleepQueries = sleepQueries
        self.strapLink = strapLink
        self.strapRecording = strapRecording
        self.strapRecorder = strapRecorder
        self.rawBackup = rawBackup
        self.reconciliation = reconciliation
        self.recordingStore = recordingStore
        self.scoring = scoring
        self.sessionState = sessionState
        self.strapGuards = strapGuards
        self.streamingLifecycle = streamingLifecycle
        self.verification = verification
        self.windowSelector = windowSelector
        self.morning = morning
    }

}

extension DeviceRecordingSession {
    /// Where a recording downloaded from the strap is filed: the session it
    /// becomes, the clock its beats are placed on, and an archived night it
    /// merges into (Recover of a night already scored from the stream).
    struct DownloadPlacement {
        let sessionId: UUID
        let sessionType: SessionType
        let startDate: Date
        let deviceProvenance: DeviceProvenance?
        let existing: HRVSession?
    }

    /// Start a new collection session (device internal recording)
    /// H10: exercise recording. Verity Sense: offline PPI recording.
    ///
    /// Refused while a night is paused or being ended: that night owns the
    /// current session and the recording phase, and an ending is still taking
    /// its recording off the strap. The start publishes its session once the
    /// strap has answered, so it holds the recorder until then and no other
    /// recording starts meanwhile (`SessionState.RecorderClaim`).
    /// - Parameter sessionType: The type of session (overnight, nap, or quick)
    func startSession(sessionType: SessionType = .overnight) async throws {
        try strapGuards.requireConnectedWithNoNightHeld(starting: "a strap recording")
        let claim = sessionState.claimRecorder()
        defer { sessionState.releaseRecorder(claim) }
        // The strap's own answer, not a flag a stopped recording left behind.
        await strapRecorder.refreshRecordingState(
            until: Date().addingTimeInterval(StrapRecordingPolicy.featureReadyWindowSeconds)
        )
        guard !strapRecording.isRecordingOnDevice else {
            throw RRCollector.CollectorError.alreadyRecording
        }
        let session = HRVSession(sessionType: sessionType, deviceProvenance: deviceRecordingProvenance())
        let startTime = Date()
        guard !reconciliation.sessionExists(session.id) else {
            throw RRCollector.CollectorError.sessionExists
        }
        try await strapRecorder.startRecording()
        await publishDeviceRecordingStarted(session: session, startTime: startTime)
        // Persisted at once, with the phase just set: survives app crashes,
        // phone reboots, etc.
        recordingStore.persist(sessionId: session.id, startTime: startTime, sessionType: sessionType)
    }

    /// Captured before starting — tracks source device and collection method.
    func deviceRecordingProvenance() -> DeviceProvenance {
        DeviceProvenance.current(
            deviceId: strapLink.connectedDeviceId ?? "unknown",
            deviceModel: strapLink.connectedDeviceType?.displayName ?? "Polar device",
            deviceType: strapLink.connectedDeviceType,
            firmwareVersion: nil,
            recordingMode: .deviceInternal
        )
    }

    /// Mark the session active in-app. Without `sessionState.isCollecting`, RecordView's
    /// isSessionActive check stays false (isOvernightStreaming and
    /// isCollecting both default false on this path), so the "Choose
    /// Session" picker keeps drawing on top of an already-running
    /// device recording — making it look like the start button did nothing.
    private func publishDeviceRecordingStarted(session: HRVSession, startTime: Date) async {
        sessionState.currentSession = session
        sessionState.collectedPoints = []
        streamingLifecycle.sessionStartTime = startTime
        sessionState.isCollecting = true
        sessionState.recordingPhase = .deviceRecording
    }

    /// Stop the device recording, download it and score it. The Retry card
    /// after a failed download is this same call: the session is resolved,
    /// dated and assembled exactly as a first Stop would.
    ///
    /// Only a recording that started since the session began is taken
    /// (`fetchRecording`'s date filter): the strap keeps the previous night
    /// until the next recording clears it, and that file is not this one.
    ///
    /// While a night's ending is in progress the strap's recording is that
    /// night's, which the ending downloads itself; nothing is done and nil is
    /// returned. While a workout records, the strap's recording is the
    /// workout's backup: it is left alone, `alreadyRecording` is shown, and
    /// nil is returned.
    func stopSession() async throws -> HRVSession? {
        guard !strapGuards.isHeldElsewhere("stopping") else { return nil }
        guard strapLink.connectionState == .connected else {
            throw RRCollector.CollectorError.notConnected
        }
        // The download runs from the tap; see `stopOvernightStreaming`.
        let bgTask = BackgroundTaskAssertion.forRecordingStop(named: "DeviceRecordingStop")
        defer { bgTask.end() }
        let claim = sessionState.claimRecorder()
        defer { sessionState.releaseRecorder(claim) }
        return await downloadAndAssemble(base: resolveBaseSession())
    }

    /// The stop's download and analysis, which publish the night when they
    /// are done. The stop holds the recorder over them, so no recording
    /// starts under them (`SessionState.RecorderClaim`).
    private func downloadAndAssemble(base: HRVSession?) async -> HRVSession {
        let transfer = strapRecorder.beginTransfer()
        defer { strapRecorder.endTransfer(transfer) }
        let recording: StrapRecording
        let placement: DownloadPlacement
        do {
            recording = try await strapRecorder.fetchArmedRecording(recordedSince: base?.startDate, budget: .attended, transfer: transfer)
            placement = try await self.placement(for: recording, base: base)
        } catch {
            return await makeFailedSession(from: base ?? HRVSession(), error: error)
        }
        return await assembleDownloadedSession(recording, placement: placement)
    }

    /// The session on record keeps its id and clock, and merges with its
    /// archived copy when there is one (a placeholder night found in the
    /// archive), as Recover does. With none, the recording is filed as its
    /// own night, dated by its own start (throwing as `recordingStart` does).
    private func placement(for recording: StrapRecording, base: HRVSession?) async throws -> DownloadPlacement {
        guard let base else {
            return DownloadPlacement(
                sessionId: UUID(), sessionType: .overnight,
                startDate: try await recordingStart(recording),
                deviceProvenance: deviceRecordingProvenance(), existing: nil
            )
        }
        let archived = archive.store.exists(base.id) ? archive.retrieveOrLog(base.id) : nil
        return DownloadPlacement(
            sessionId: base.id, sessionType: base.sessionType, startDate: base.startDate,
            deviceProvenance: base.deviceProvenance ?? deviceRecordingProvenance(), existing: archived
        )
    }

    /// Create a failed session, update UI state, and return it
    func makeFailedSession(from base: HRVSession, error: Error) async -> HRVSession {
        let failedSession = HRVSession(
            id: base.id,
            startDate: base.startDate,
            endDate: Date(),
            state: .failed,
            sessionType: base.sessionType,
            rrSeries: nil,
            analysisResult: nil,
            artifactFlags: nil,
            deviceProvenance: base.deviceProvenance
        )
        sessionState.currentSession = failedSession
        sessionState.lastError = error
        return failedSession
    }

    /// Backup raw RR data immediately (non-fatal on failure)
    @discardableResult
    func backupRawData(_ points: [RRPoint], sessionId: UUID, startDate: Date? = nil) -> Bool {
        guard !points.isEmpty else { return false }
        do {
            try rawBackup.backup(
                points: points,
                sessionId: sessionId,
                deviceId: strapLink.connectedDeviceId,
                captureDate: startDate
            )
            return true
        } catch {
            debugLog("[RRCollector] Warning: Failed to backup raw RR data: \(error)", level: .warning)
            return false
        }
    }
}

extension DeviceRecordingSession.DownloadPlacement {
    /// The session a placement fails as when its beats are too few.
    var failedBase: HRVSession {
        HRVSession(
            id: sessionId, startDate: startDate, endDate: nil, state: .collecting,
            sessionType: sessionType, rrSeries: nil, analysisResult: nil, artifactFlags: nil,
            deviceProvenance: deviceProvenance
        )
    }
}
