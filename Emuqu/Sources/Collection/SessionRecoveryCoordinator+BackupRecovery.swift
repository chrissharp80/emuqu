// Backup and corrupted-session recovery: restoring from the app's own on-disk
// backups through `SessionRecoveryService`, a night re-scored or a workout rebuilt
// from its track backup and, when the strap holds it, the strap's recording.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// The ids whose deletion mark was stored.
    @discardableResult
    /// Workout backups carry a WorkoutTrackBackup header and must
    /// rebuild via WorkoutRecoveryService (GPS / distance / TRIMP), NOT the HRV
    /// path. And the H10 records the full workout internally, so we pull that
    /// complete recording from the strap when it's connected — it survives the
    /// BLE drop + crash the streamed disk backup misses.
    ///
    /// `recordedType` is the type the recording was started as, when known
    /// (the launch alert's persisted state); see
    /// `SessionRecoveryService.recoveredSessionType`.
    func recoverFromBackup(_ sessionId: UUID, recordedType: SessionType? = nil) async -> HRVSession? {
        if services.workoutTrackBackup.retrieve(sessionId) != nil {
            return await recoverWorkoutFromBackup(sessionId)
        }
        let session = await recoverHRVFromBackup(sessionId, recordedType: recordedType)
        if session?.state == .complete {
            await MainActor.run { archiveSignal.notifyChanged() }
        }
        if let session, session.state == .paused { await holdKeptPausedNight(session) }
        return session
    }

    /// The archive kept a paused copy of the night holding more than its
    /// backup (`SessionRecoveryService.archivedCopyHoldingMore`): it is still
    /// paused, not saved. It goes on the Record tab, as a Resume puts it, so
    /// the night can be resumed or finished there, which is what the caller
    /// then says. Not while another recording holds the Record tab.
    private func holdKeptPausedNight(_ session: HRVSession) async {
        guard !sessionState.isCollecting, streamingLifecycle.pausedSession == nil else { return }
        await holdPaused(session)
    }

    private func recoverHRVFromBackup(_ sessionId: UUID, recordedType: SessionType?) async -> HRVSession? {
        await recoveryService.recoverFromBackup(
            sessionId,
            recordedType: recordedType,
            analyze: { [self] session, window, flags, capacity in
                await morning.analyze(session, window: window, flags: flags, peakCapacity: capacity)
            },
            analyzeWithCapacity: { [self] session, capacity in
                await morning.analyze(session, peakCapacity: capacity)
            },
            supersedeSameNight: { [self] session in
                morning.supersedeSameNightSession(newSession: &session)
            },
            computeRecoveryScore: { [self] session, analysisResult in
                await enrichedRecoveryScore(session: session, analysisResult: analysisResult)
            }
        )
    }

    /// Enriched scoring: ensure the analysisResult has a fresh training context (a crash
    /// before the original training fetch leaves it nil), then compute the
    /// composite. Without this, the backup recovery path archives the session
    /// with a nil `recoveryScore` and the dashboard recomputes the score live
    /// on every render until the user taps Reanalyze.
    func enrichedRecoveryScore(session: HRVSession, analysisResult: HRVAnalysisResult?) async -> RecoveryScoreOutcome? {
        var enriched = analysisResult
        if enriched?.trainingContext == nil,
           let fresh = await scoring.createTrainingContextEnsuringFresh(relativeTo: session.endDate ?? session.startDate) {
            enriched?.trainingContext = fresh
        }
        return await morning.computeRecoveryScore(for: session, from: enriched)
    }

    /// Rebuild a crashed/interrupted WORKOUT from its on-disk backups,
    /// preferring the H10's complete on-device recording when the strap is
    /// connected. Routed here from `recoverFromBackup` for workout-type
    /// backups; the HRV path can't reconstruct GPS / distance / TRIMP.
    ///
    /// Returns the session only once it is in the archive. A rebuild whose
    /// archive write failed returns nil, as the HRV path does, with no review
    /// card and no archive-change signal: every caller reads a returned
    /// session as recovered and saved. Its backups are kept, so it can still
    /// be recovered from Lost Sessions.
    func recoverWorkoutFromBackup(_ sessionId: UUID) async -> HRVSession? {
        let strap = await strapRecordingForWorkoutRecovery(sessionId: sessionId)
        let outcome = await WorkoutRecoveryService.recover(
            sessionId: sessionId, reason: .appCrashed,
            archive: archive, rawBackup: rawBackup, cloudSyncManager: cloudSyncManager,
            workoutTrackBackup: services.workoutTrackBackup, savedRouteStore: services.savedRouteStore, settingsManager: settingsManager,
            strapRRPoints: strap?.points
        )
        guard let outcome, outcome.wasArchived else {
            keepUnsavedDownload(strap?.recording)
            return nil
        }
        if let strap { noteSaved(strap.recording, leavingOut: outcome.droppedTail, of: outcome.session) }
        await MainActor.run {
            archiveSignal.notifyChanged()
            // Surface for review/trim instead of silently keeping a
            // possibly-wrong-length session.
            morningCoordination.recoveredWorkoutReview = SessionRecoveryMath.makeRecoveredWorkoutReview(from: outcome.session)
        }
        return outcome.session
    }

    /// The H10 keeps recording internally through a crash. Its recording of
    /// this workout (one that started after the workout did, and no later
    /// than the workout's last known moment) is downloaded, stopping it if it
    /// still runs, and placed on the workout's clock by the recording's own
    /// start, as the live finish places it. A recording that began after the
    /// workout was last heard from belongs to a later session (an overnight
    /// armed that evening): it is kept aside as a rescue backup, as the
    /// overnight merge does. nil → the recovery service falls back to the
    /// streamed disk backup it reads on its own.
    private func strapRecordingForWorkoutRecovery(sessionId: UUID) async -> PulledStrapRecording? {
        guard let backup = services.workoutTrackBackup.retrieve(sessionId),
              strapGuards.strapRecordingOwner(otherThan: sessionId) == nil else { return nil }
        let workoutStart = backup.header.startDate
        let transfer = strapRecorder.beginTransfer()
        defer { strapRecorder.endTransfer(transfer) }
        guard await strapRecorder.reconnectForTransfer(transfer), strapRecorder.device.isRecordingOnDevice || strapRecorder.device.hasStoredExercise,
              let recording = await strapRecorder.fetchRecordingIfAvailable(recordedSince: workoutStart, transfer: transfer),
              !recording.points.isEmpty else {
            debugLog("[Recovery] Workout strap recovery: no usable H10 recording — using disk backup")
            return nil
        }
        guard Self.recording(startedAt: recording.startedAt, belongsToWorkoutLastHeardAt: Self.lastKnownMoment(of: backup)) else {
            let keptAside = strapRecorder.device.rescueToBackup(recording)
            debugLog("[Recovery] Workout strap recovery: the strap's recording began after the workout — \(keptAside ? "kept as a rescue backup" : "the rescue backup failed; the strap keeps it"); using disk backup")
            return nil
        }
        debugLog("[Recovery] Workout strap recovery: pulled \(recording.points.count) beats from H10")
        return PulledStrapRecording(recording: recording, points: recording.points(onClockOf: workoutStart))
    }
}
