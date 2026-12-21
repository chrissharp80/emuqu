// A workout the app died during: finding the interrupted recording and
// recovering it from the strap, on request or at launch.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// Resolve the sessionId of an interrupted WORKOUT to recover: the
    /// persisted crash flag, else the newest un-archived on-disk WORKOUT
    /// backup (one with a WorkoutTrackBackup header), since after a crash the
    /// off-main flag save may not have landed. A workout still recording or
    /// finalizing is live, not interrupted, and is excluded on both paths.
    /// The backup scan is disk I/O, runs detached, and narrows by the index
    /// before opening a file (decoding every backup held the first screen
    /// for about seven seconds).
    func findInterruptedWorkoutSessionId() async -> UUID? {
        let live = liveRecordingIds()
        if let flagged = flaggedInterruptedWorkoutId(live: live) { return flagged }
        let archive = self.archive
        let (rawBackup, tracks) = (rawBackup, services.workoutTrackBackup)
        return await Task.detached(priority: .userInitiated) {
            // Only the last 24h: a genuine crash recovery is for something
            // that just happened, not a stale or corrupt old backup.
            let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
            let candidates = unrecoveredBackupIds(since: cutoff, archive: archive, rawBackup: rawBackup)
                .filter { !live.contains($0) }
            return newestWorkoutBackup(among: candidates, in: rawBackup, tracks: tracks, capturedSince: cutoff)
        }.value
    }

    /// The workout the persisted crash flag names, when it is neither live
    /// nor archived. Read synchronously, without touching the backups.
    private func flaggedInterruptedWorkoutId(live: Set<UUID>) -> UUID? {
        guard let state = recordingStore.load(),
              state.sessionType == .workout,
              !live.contains(state.sessionId),
              !archive.store.exists(state.sessionId) else { return nil }
        return state.sessionId
    }

    /// Direct, strap-first recovery for an interrupted WORKOUT — pulls the
    /// H10's complete on-device recording and rebuilds the workout WITHOUT
    /// the Lost Sessions disk-list (which lists on-disk partials, never the
    /// strap, and can't surface a strap-only session). Keyed off the
    /// persisted recording state so it targets EXACTLY the crashed workout,
    /// not a pile of old backups. Returns the recovered session once it is
    /// archived, or nil when there's nothing to recover (no interrupted
    /// workout, or neither the strap nor disk has usable data — e.g. strap
    /// not connected) or the archive write failed. Only an archived recovery
    /// clears the crash marker.
    func recoverInterruptedWorkoutFromStrap() async -> HRVSession? {
        guard let sessionId = await findInterruptedWorkoutSessionId() else { return nil }
        let session = await recoverWorkoutFromBackup(sessionId)
        if session != nil { clearPersistedRecordingState(ifItIs: sessionId) }
        return session
    }

    /// The persisted marker names ONE recording. The workout lookup can fall
    /// back to the newest unarchived workout backup when the marker is for an
    /// overnight session, and clearing the marker unconditionally then wiped an
    /// interrupted night's record along with it.
    private func clearPersistedRecordingState(ifItIs sessionId: UUID) {
        recordingStore.clear(ifItIs: sessionId)
    }

    /// Called once at app launch. If a WORKOUT was recording when the app
    /// died (the persisted recording flag is still set — it's written at
    /// workout start and cleared on a normal finish — and the session was
    /// never archived), auto-connect the last strap, pull its complete
    /// on-device recording, MERGE it with the already-streamed disk data, and
    /// archive it — so the user never has to manually recover.
    ///
    /// Best-effort and non-blocking: if the strap can't be reached within a
    /// short window the persisted flag is LEFT set, so the manual "Recover
    /// workout from strap" card still offers it (and the user can recover
    /// disk-only, or wait until the strap is next connected to get the merge).
    /// A recovery whose archive write fails leaves the flag set and the
    /// attempt counted, so the manual card still offers the workout.
    func autoRecoverInterruptedWorkoutOnLaunch() async {
        // The flagged workout is registered before the backup scan awaits:
        // the launch alert's Save waits on it and must find it running.
        let flagged = flaggedInterruptedWorkoutId(live: liveRecordingIds())
        guard claimFlaggedWorkout(flagged) else { return }
        defer { if let flagged { InterruptedWorkoutAutoRecovery.end(flagged) } }
        guard let sessionId = await findInterruptedWorkoutSessionId() else { return }
        InterruptedWorkoutAutoRecovery.begin(sessionId)
        defer { InterruptedWorkoutAutoRecovery.end(sessionId) }
        guard AutoRecoveryAttempts.remain(for: sessionId), await strapReachedForAutoRecovery(of: sessionId) else { return }
        // Counted only now, as the memory-heavy pull starts: a launch with the
        // strap out of range is not an attempt.
        AutoRecoveryAttempts.record(sessionId)
        guard await recoverWorkoutFromBackup(sessionId) != nil else { return }
        clearPersistedRecordingState(ifItIs: sessionId)
        AutoRecoveryAttempts.clear(sessionId)
        debugLog("[RRCollector] Auto-recovery: merged strap + streamed and archived interrupted workout")
    }

    /// Registers the flagged workout for this auto-recovery. False when the
    /// launch alert's Save or Resume registered it first: that recovery is
    /// under way, and this one stays out of it. No flagged workout: true.
    private func claimFlaggedWorkout(_ flagged: UUID?) -> Bool {
        guard let flagged else { return true }
        guard InterruptedWorkoutAutoRecovery.claim(flagged) else {
            debugLog("[RRCollector] Auto-recovery: the interrupted workout is already being recovered from the launch alert")
            return false
        }
        return true
    }

    /// The strap is reached, still records, and no new recording took it over
    /// while it was being reached. Otherwise recovery is left to the manual card.
    private func strapReachedForAutoRecovery(of sessionId: UUID) async -> Bool {
        guard await strapReadyForAutoRecovery() else {
            debugLog("[RRCollector] Auto-recovery: strap not reachable — deferring to manual card")
            return false
        }
        // A workout started while the strap was being reached: its recording
        // is the one on the strap now, and fetching it would stop it and
        // file its beats under the interrupted workout.
        if let current = recordingStore.load(), current.sessionId != sessionId {
            debugLog("[RRCollector] Auto-recovery: a new recording started — deferring to manual card")
            return false
        }
        return true
    }

    /// Get the strap connected so its on-device recording is reachable, and
    /// read whether it still records.
    private func strapReadyForAutoRecovery() async -> Bool {
        let transfer = strapRecorder.beginTransfer()
        defer { strapRecorder.endTransfer(transfer) }
        guard await strapRecorder.reconnectForTransfer(transfer) else { return false }
        await strapRecorder.refreshRecordingState(
            until: Date().addingTimeInterval(StrapRecordingPolicy.featureReadyWindowSeconds)
        )
        return strapRecorder.device.isRecordingOnDevice
    }
}

// MARK: - File-scope helpers
//
// Each names no member of `SessionRecoveryCoordinator` and calls nothing on it,
// so none needs to be inside the type.

/// Backups indexed since `cutoff` that no session holds. A workout the user
/// deleted or rejected keeps its backup, and a backup already folded into a
/// session is marked archived; neither is an interrupted workout.
private func unrecoveredBackupIds(since cutoff: Date, archive: SessionArchive, rawBackup: RawRRBackup) -> [UUID] {
    let excluded = Set(archive.store.entries.map(\.sessionId)).union(archive.store.deletedIds)
    let unarchived = Set(rawBackup.unarchivedSessionIds)
    return rawBackup.sessionIds(indexedSince: cutoff).filter { !excluded.contains($0) && unarchived.contains($0) }
}

/// The newest of `candidates` that decodes, is dated inside the window by its
/// own header, and carries a workout track — the checks the index cannot
/// answer. Only the day's candidates reach here, so only their files are read.
private func newestWorkoutBackup(
    among candidates: [UUID], in rawBackup: RawRRBackup, tracks workoutTracks: WorkoutTrackBackup, capturedSince cutoff: Date
) -> UUID? {
    return candidates
        .compactMap { rawBackup.readableBackup($0) }
        .filter { $0.captureDate >= cutoff && workoutTracks.retrieve($0.id) != nil }
        .max { $0.captureDate < $1.captureDate }?
        .id
}
