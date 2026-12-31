// The strap's own recording of a session: pulling it on the session's clock,
// keeping a download that could not be saved, and merging it into an archived
// workout ("Recover session").

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// A strap recording downloaded for a session, on that session's clock.
    struct PulledStrapRecording {
        let recording: StrapRecording
        let points: [RRPoint]
        /// `points` leave out beats of `recording` that are not the session's
        /// (`SessionRecoveryCoordinator.withinNight`), so saving the session
        /// does not save the whole recording.
        var leftBeatsOut = false
    }

    /// A session that could not be saved with the strap's beats must not
    /// leave them only in memory: they are kept as a rescue backup, offered in
    /// Lost Sessions, and the strap is not cleared over them
    /// (`StrapRecordingPolicy.recordingIsSaved`). A session that was saved
    /// with them puts the recording on the saved record itself
    /// (`StrapRecordingState.noteSaved`).
    func keepUnsavedDownload(_ recording: StrapRecording?) {
        guard let recording else { return }
        let keptAside = strapRecorder.device.rescueToBackup(recording)
        debugLog("[Recovery] The session could not be saved with the strap's \(recording.points.count) beats — \(keptAside ? "kept as a rescue backup" : "the rescue backup failed")", level: .warning)
    }

    /// The strap's recording is on the saved record once the beats the save
    /// left out (`WorkoutRecoveryService.Outcome.droppedTail`) are on disk
    /// (`RawRRBackup.keepDroppedBeats`). When they could not be written it is
    /// not marked saved, so the next arming rescues it instead of clearing
    /// the strap's only copy of them.
    func noteSaved(_ recording: StrapRecording, leavingOut dropped: [RRPoint], of workout: HRVSession) {
        let deviceId = strapRecorder.linkState.connectedDeviceId
        let kept = rawBackup.keepDroppedBeats(dropped, leftOutOf: workout.id, workoutStart: workout.startDate, deviceId: deviceId)
        guard kept.isOnDisk else {
            debugLog("[Recovery] Strap recording not marked saved: the beats the workout left out are not on disk, so the strap keeps its copy", level: .warning)
            return
        }
        strapRecorder.device.noteSaved(recording, beatsWritten: recording.points.count)
    }

    enum StrapAugmentResult {
        case merged(durationSec: Double, beats: Int)
        case notConnected
        case noStrapData
        case failed
    }

    /// "Recover session" — download the strap's complete recording and MERGE it
    /// into an already-archived workout, then auto-trim the end (HR drop). The
    /// strap holds the full heart-rate session even when the phone-side stream
    /// was partial, so this restores the true duration/HR. (The strap carries
    /// HR, not GPS — distance still comes from the recorded route.)
    func augmentWorkoutFromStrap(sessionId: UUID) async -> StrapAugmentResult {
        guard strapRecorder.linkState.connectionState == .connected else { return .notConnected }
        guard let session = archive.retrieveOrLog(sessionId) else { return .failed }
        let transfer = strapRecorder.beginTransfer()
        defer { strapRecorder.endTransfer(transfer) }
        guard let strap = await pullStrapRecording(for: session, transfer: transfer) else { return .noStrapData }
        let merged = SessionRecoveryMath.mergedWorkoutPoints(
            existing: session.rrSeries?.points ?? [], strapRR: strap.points,
            sessionId: sessionId, sessionStart: session.startDate
        )
        guard let outcome = await WorkoutRecoveryService.recover(
            sessionId: sessionId, reason: .appCrashed,
            archive: archive, rawBackup: rawBackup, cloudSyncManager: cloudSyncManager,
            workoutTrackBackup: services.workoutTrackBackup, savedRouteStore: services.savedRouteStore, settingsManager: settingsManager,
            overrideRRPoints: merged, autoTrimOverride: true
        ), outcome.wasArchived else {
            keepUnsavedDownload(strap.recording)
            return .failed
        }
        return await noteAugmented(outcome, from: strap, mergedCount: merged.count)
    }

    /// The augmented workout is in the archive with the strap's beats, so
    /// the strap's copy goes on the saved record once the beats the
    /// auto-trim cut are on disk too (`noteSaved(_:leavingOut:of:)`).
    private func noteAugmented(
        _ outcome: WorkoutRecoveryService.Outcome, from strap: PulledStrapRecording, mergedCount: Int
    ) async -> StrapAugmentResult {
        let session = outcome.session
        noteSaved(strap.recording, leavingOut: outcome.droppedTail, of: session)
        await MainActor.run { archiveSignal.notifyChanged() }
        let dur = (session.endDate ?? session.startDate).timeIntervalSince(session.startDate)
        return .merged(durationSec: dur, beats: session.rrSeries?.points.count ?? mergedCount)
    }

    /// The strap's recording of `session`, on the session's clock: one that
    /// began during it. Nothing is taken while another session owns the
    /// strap's recording (`StrapRecordingGuards.strapRecordingOwner`): a live
    /// one, a workout the app died during, a paused night or a night awaiting
    /// acceptance. A recording that turns out to be another
    /// session's is not dropped: it goes to the rescue backup, and if that
    /// fails the strap's copy is not saved (`isStrapRecordingSaved`), so the
    /// next start rescues it again instead of clearing it. Both callers are
    /// buttons the user waits on, so the download is `userWaits`, under the
    /// caller's `transfer`.
    func pullStrapRecording(for session: HRVSession, transfer: StrapTransfer) async -> PulledStrapRecording? {
        let end = session.endDate ?? session.startDate
        let storedIsThisSession = strapRecorder.device.storedExerciseDate.map {
            StrapRecordingPolicy.recording(startedAt: $0, belongsToSessionStartedAt: session.startDate) && $0 <= end
        } ?? false
        // A recording still running is only dated once it is downloaded; the
        // check after the download catches one that is not this session's.
        guard strapGuards.strapRecordingOwner(otherThan: session.id) == nil,
              strapRecorder.device.isRecordingOnDevice || storedIsThisSession else {
            debugLog("[RRCollector] Strap's recording is not from this session — not merging it")
            return nil
        }
        guard let recording = await strapRecorder.fetchRecordingIfAvailable(recordedSince: session.startDate, budget: .userWaits, transfer: transfer),
              !recording.points.isEmpty else { return nil }
        guard let recordedStart = recording.startedAt, recordedStart <= end else {
            let keptAside = strapRecorder.device.rescueToBackup(recording)
            debugLog("[RRCollector] Downloaded recording is not from this session — \(keptAside ? "kept as a rescue backup" : "the rescue backup failed; the strap keeps it")")
            return nil
        }
        return PulledStrapRecording(recording: recording, points: recording.points(onClockOf: session.startDate))
    }
}
