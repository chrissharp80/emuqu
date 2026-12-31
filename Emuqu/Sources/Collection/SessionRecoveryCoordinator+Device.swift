import Foundation

// Taking a recording off the strap for review (Recover, Retry), where that
// recording is placed, and the recovery service built over this coordinator's parts.

extension SessionRecoveryCoordinator {
    // MARK: - Recovery Service

    /// The recovery service, built on first use over this coordinator's parts.
    var recoveryService: SessionRecoveryService {
        if let existing = cachedRecoveryService { return existing }
        let service = SessionRecoveryService(
            archive: archive,
            rawBackup: rawBackup,
            artifactDetector: artifactDetector,
            windowSelector: windowSelector,
            cloudSyncManager: cloudSyncManager,
            baselineTracker: baselineTracker,
            settingsManager: settingsManager,
            breadcrumbStore: services.breadcrumbStore,
            workoutTrackBackup: services.workoutTrackBackup,
            exportToHealth: Self.healthExport(writes: healthWrites, settingsManager: settingsManager)
        )
        cachedRecoveryService = service
        return service
    }

    /// A recovered night's export to Apple Health, read against the setting
    /// at the time of recovery. Not awaited: the night is already archived.
    private static func healthExport(writes: HealthWriteAndObserve, settingsManager: SettingsManager) -> @Sendable (HRVSession) -> Void {
        { session in
            Task { @MainActor in await exportIfEnabled(session, writes: writes, settingsManager: settingsManager) }
        }
    }

    @MainActor
    private static func exportIfEnabled(_ session: HRVSession, writes: HealthWriteAndObserve, settingsManager: SettingsManager) async {
        guard settingsManager.settings.exportsToAppleHealth else { return }
        do {
            try await writes.exportSessionMetrics(from: session)
            PendingNightExports.record(session.id, exported: true)
        } catch {
            debugLog("[Recovery] Apple Health export of a recovered night failed, kept for a retry: \(error.localizedDescription)")
            PendingNightExports.record(session.id, exported: false)
        }
    }

    // MARK: - Retry Fetch

    /// The Retry card after a failed download: the device-recording Stop
    /// again, so the session is resolved, date-checked, dated and assembled
    /// exactly as the first attempt was.
    func retryFetchRecording() async throws -> HRVSession? {
        try await deviceRecording.stopSession()
    }

    // MARK: - Recover from Device

    /// Take the strap's recording off it (stopping one still running) and
    /// present it for review. An earlier night the app never downloaded may
    /// legitimately be the one recovered; it is then dated by its own start
    /// and filed as that night, never as tonight.
    func recoverFromDevice() async throws -> HRVSession? {
        debugLog("[Recovery] ========== START recoverFromDevice ==========")
        // An earlier operation's error must not stand in for this one's.
        sessionState.lastError = nil
        try checkRecoverable()
        let claim = sessionState.claimRecorder()
        defer { sessionState.releaseRecorder(claim) }
        let recording = try await downloadForRecovery()
        let placement = try await recoveryPlacementShowingFailure(for: recording)
        let session = await deviceRecording.assembleDownloadedSession(recording, placement: placement)
        debugLog("[Recovery] ========== END recoverFromDevice: \(session.id.uuidString.prefix(8)) \(session.state) ==========")
        guard session.state == .complete else {
            throw sessionState.lastError ?? RRCollector.CollectorError.insufficientData
        }
        return session
    }

    /// Recover needs the strap, must not take a recording another session
    /// owns (`StrapRecordingGuards.strapRecordingOwner`: a live session, an
    /// interrupted workout, a paused night or one awaiting acceptance), and
    /// does not offer a recording already downloaded and saved.
    private func checkRecoverable() throws {
        guard strapRecorder.linkState.connectionState == .connected else { throw recoveryRefused(RRCollector.CollectorError.notConnected) }
        guard strapGuards.strapRecordingOwner() == nil else { throw recoveryRefused(RRCollector.CollectorError.alreadyRecording) }
        // A download already taking the strap's recordings off it
        // (`RRCollector.downloadHeldStrapRecordings`) would file this one twice.
        guard strapRecorder.device.transfersInFlight == 0 else { throw recoveryRefused(PolarManager.PolarError.strapBusyWithTransfer) }
        let device = strapRecorder.device
        let alreadySaved = device.hasStoredExercise && device.storedExerciseDate != nil
            && !device.isRecordingOnDevice && !strapGuards.hasUnrecoveredData
        guard !alreadySaved else { throw recoveryRefused(RRCollector.CollectorError.strapRecordingAlreadySaved) }
    }

    private func recoveryRefused(_ error: Error) -> Error {
        debugLog("[Recovery] Not recovering: \(error)")
        sessionState.lastError = error
        return error
    }

    private func downloadForRecovery() async throws -> StrapRecording {
        let transfer = strapRecorder.beginTransfer()
        defer { strapRecorder.endTransfer(transfer) }
        do {
            let recording = try await strapRecorder.fetchRecording(recordedSince: nil, budget: .attended, transfer: transfer)
            debugLog("[Recovery] Got \(recording.points.count) beats from strap, started \(recording.startedAt?.description ?? "unknown")")
            return recording
        } catch {
            debugLog("[Recovery] Strap download failed: \(error)")
            sessionState.lastError = error
            throw error
        }
    }

    /// `recoveryPlacement`, with a sleep read Apple Health did not answer
    /// shown as the recovery's error. Nothing is filed, and the strap keeps
    /// its copy for the next Recover.
    private func recoveryPlacementShowingFailure(for recording: StrapRecording) async throws -> DeviceRecordingSession.DownloadPlacement {
        do {
            return try await recoveryPlacement(for: recording)
        } catch {
            debugLog("[Recovery] Recording carries no start and Apple Health did not answer the sleep read: \(error)")
            sessionState.lastError = error
            throw error
        }
    }

    /// Tonight's session only takes a recording that started during it. Any
    /// other recording is dated by its own start and merged into that
    /// night's archived session when there is one. The strap does not say
    /// what kind of reading it recorded, so the recording's length types it
    /// (`SessionType.ofUntypedRecording`): a short one is a quick reading of
    /// its own, never merged into a night.
    private func recoveryPlacement(for recording: StrapRecording) async throws -> DeviceRecordingSession.DownloadPlacement {
        if let tonight = persistedSessionOwning(recording) { return tonight }
        let start = try await deviceRecording.recordingStart(recording)
        let sessionType = SessionType.ofUntypedRecording(
            beatCount: recording.points.count, duration: StrapExerciseDecoder.durationSeconds(of: recording.points)
        )
        if sessionType == .overnight, let existing = archivedNightToMergeInto(recording, start: start) {
            // One clock from the earlier start. A start that was only
            // estimated can't place the beats, so they stay on the night's own.
            let clockStart = recording.startedAt == nil ? existing.startDate : min(existing.startDate, start)
            return DeviceRecordingSession.DownloadPlacement(
                sessionId: existing.id, sessionType: existing.sessionType, startDate: clockStart,
                deviceProvenance: existing.deviceProvenance, existing: existing
            )
        }
        return DeviceRecordingSession.DownloadPlacement(
            sessionId: UUID(), sessionType: sessionType, startDate: start,
            deviceProvenance: deviceRecording.deviceRecordingProvenance(), existing: nil
        )
    }

    private func persistedSessionOwning(_ recording: StrapRecording) -> DeviceRecordingSession.DownloadPlacement? {
        guard let persisted = recordingStore.load(), persisted.sessionType != .workout,
              let start = recording.startedAt,
              StrapRecordingPolicy.recording(startedAt: start, belongsToSessionStartedAt: persisted.startTime)
        else { return nil }
        debugLog("[Recovery] Recording started \(start), during the persisted session \(persisted.sessionId.uuidString.prefix(8))")
        let existing = archive.store.exists(persisted.sessionId) ? archive.retrieveOrLog(persisted.sessionId) : nil
        return DeviceRecordingSession.DownloadPlacement(
            sessionId: persisted.sessionId, sessionType: persisted.sessionType, startDate: persisted.startTime,
            deviceProvenance: existing?.deviceProvenance ?? deviceRecording.deviceRecordingProvenance(),
            existing: existing
        )
    }

    /// The archived overnight a recovered recording merges into, by the same
    /// rule and preference as every other merge (`SessionMerger.relation`,
    /// `ArchiveStore.mergeTarget`): a copy of the same recording first, else
    /// the nearest segment of the same sleep within the merge gap when merging
    /// is on and the recording's start is known. Only an overnight of the same
    /// night of the sleep schedule is a candidate (`ArchiveStore.sharesNightAnchor`).
    /// A segment absorbed into another entry's beats (a paused night's
    /// earlier half, `SessionLinks.absorbedIds`) is never the target: its
    /// night is the entry that absorbed it, the resumed night's final
    /// session. Recordings further apart stay separate nights.
    private func archivedNightToMergeInto(_ recording: StrapRecording, start: Date) -> HRVSession? {
        let settings = settingsManager.settings
        var probe = HRVSession(startDate: start, sessionType: .overnight)
        probe.endDate = start.addingTimeInterval(StrapExerciseDecoder.durationSeconds(of: recording.points))
        let allowsSameSleep = settings.sessionMergeMode != .off && recording.startedAt != nil
        let gap = allowsSameSleep ? settings.effectiveMergeGapSeconds : nil
        guard let target = archive.store.lockedMergeTarget(for: probe, sameSleepGap: gap),
              let session = archive.retrieveOrLog(target.sessionId) else { return nil }
        debugLog("[Recovery] Same-night session \(session.id.uuidString.prefix(8)) (\(session.rrSeries?.points.count ?? 0) beats, source \(session.dataSourceSummary?.selectedSource ?? "nil"))")
        return session
    }
}

extension SessionRecoveryCoordinator {
    /// The last moment the workout's own backup records: its newest GPS fix
    /// or sample, else its start.
    static func lastKnownMoment(of backup: WorkoutTrackBackup.Recovered) -> Date {
        let start = backup.header.startDate
        let lastSample = backup.samples.map(\.offsetSec).max().map { start.addingTimeInterval(TimeInterval($0)) }
        return [start, backup.track.last?.timestamp, lastSample].compactMap { $0 }.max() ?? start
    }

    /// Whether a recording that began at `start` can be the workout's: one
    /// with no start cannot be placed, and one that began more than
    /// `armingSlackSeconds` after the workout was last heard from is a later
    /// session's. The slack covers a workout that died before its first
    /// sample, while the strap was still being armed.
    static func recording(startedAt start: Date?, belongsToWorkoutLastHeardAt lastKnown: Date) -> Bool {
        guard let start else { return false }
        return start <= lastKnown.addingTimeInterval(armingSlackSeconds)
    }

    static let armingSlackSeconds: TimeInterval = 15 * 60
}
