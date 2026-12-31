// Resume after a crash: an interrupted night rebuilt and put back on the Record
// tab as paused, or reported saved when a finished copy was kept.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// What Resume made of an interrupted recording.
    enum PausedRecovery: Equatable {
        /// The night is paused, on the Record tab.
        case paused
        /// The archive held a finished copy of it with more beats than its
        /// backup (`SessionRecoveryService.archivedCopyHoldingMore`): that
        /// copy was kept as it is, and there is nothing to resume.
        case saved(SessionType)
        /// Nothing could be restored.
        case failed
    }

    /// Resume after a crash. Only a paused night is put on the Record tab: a
    /// kept finished copy put there offered Resume and Done for a night
    /// already saved, and Done saved it again.
    ///
    /// The rebuild and its analysis hold the recorder, so no recording
    /// starts under them (`SessionState.RecorderClaim`). The night is put on
    /// the Record tab unless another session took the recorder during the
    /// rebuild (`SessionState.recorderTaken`); that one keeps it, and the
    /// night, which the rebuild archived as paused, is reported saved there.
    func recoverToPausedState(_ sessionId: UUID, sessionType: SessionType) async -> PausedRecovery {
        let claim = sessionState.claimRecorder()
        defer { sessionState.releaseRecorder(claim) }
        let before = sessionState.currentSession?.id
        guard let session = await pausedRecovery(sessionId, sessionType: sessionType) else { return .failed }
        guard session.state == .paused else {
            recordingStore.clear(ifItIs: sessionId)
            return .saved(session.sessionType)
        }
        guard !sessionState.recorderTaken(since: before) else {
            debugLog("[RRCollector] Resume: another session took the recorder during the rebuild; \(sessionId.uuidString.prefix(8)) stays paused in the archive", level: .warning)
            recordingStore.clear(ifItIs: sessionId)
            return .saved(session.sessionType)
        }
        await holdPaused(session)
        recordingStore.clear(ifItIs: sessionId)
        return .paused
    }

    /// The paused night the service rebuilds, or the fuller copy it keeps.
    private func pausedRecovery(_ sessionId: UUID, sessionType: SessionType) async -> HRVSession? {
        await recoveryService.recoverToPausedState(
            sessionId,
            sessionType: sessionType,
            analyze: { [self] session, window, flags, capacity in
                await morning.analyze(session, window: window, flags: flags, peakCapacity: capacity)
            },
            analyzeWithCapacity: { [self] session, capacity in
                await morning.analyze(session, peakCapacity: capacity)
            }
        )
    }

    /// Puts a paused night on the Record tab, with Resume and Done, as it
    /// stands after a relaunch.
    func holdPaused(_ session: HRVSession) async {
        await MainActor.run { enterPausedState(session) }
        // Resume arms the strap by the night's own capture choice, not the default.
        if let usesDeviceBackup = recordingStore.captureMode() { overnightRun.usesDeviceBackup = usesDeviceBackup }
        recordingStore.persistPaused(sessionId: session.id)
    }

    @MainActor
    private func enterPausedState(_ session: HRVSession) {
        sessionState.currentSession = session
        streamingLifecycle.pausedSession = session
        streamingLifecycle.pausedBeatCount = session.rrSeries?.points.count ?? 0
        streamingLifecycle.isPaused = true
        sessionState.recordingPhase = .paused(sessionId: session.id)
        sessionState.needsAcceptance = false
        archiveSignal.notifyChanged()
    }
}
