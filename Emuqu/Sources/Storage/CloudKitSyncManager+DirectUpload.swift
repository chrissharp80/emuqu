// The upload after each archive write, outside the batch push: one session prepared
// off the main actor and saved, a forced re-upload after a rewrite, the deletion
// flag, and the Health-reading scrub while sync is off.

import CloudKit
import Combine
import Foundation
import os
import UIKit

@MainActor
extension CloudKitSyncManager {
    /// Upload a single session to CloudKit. Called after each archive write.
    /// Fire-and-forget — errors are logged, not thrown.
    /// Serialized: waits for any in-flight sync operation to avoid state mutation races.
    ///
    /// Upload eligibility:
    ///   • `.complete` sessions always sync.
    ///   • Workout sessions also sync regardless of state when they
    ///     carry a `WorkoutMetadata` payload — this picks up partials
    ///     reconstructed by `WorkoutRecoveryService` (state may be
    ///     `.complete` with a `partialDataReason`) AND legacy `.failed`
    ///     workouts that still have meaningful captured data. Without
    ///     this, a strap-died-mid-workout session would archive
    ///     locally but never appear on the user's other devices.
    ///
    /// The gate applies only to this direct upload, made right after an
    /// archive write. The batch push (`pendingPushIds`) uploads every
    /// archived entry whatever its state, so a session skipped here still
    /// goes up on the next full sync.
    ///
    /// The consent (`cloudUploadsAllowed`, which also refuses while "Delete
    /// All My Data" runs, `PurgeGate`), the schema pause and the iCloud
    /// account are checked again once the upload's turn in the serializer
    /// comes: sync can be turned off, a purge start, or the account change,
    /// while it waited behind another operation, and the index read (`hasCompleteIndexes`).
    ///
    /// A recording the archive folded into a same-night session
    /// (`SessionArchive.archivedId(of:)`) is uploaded as that session, queued
    /// again first: its iCloud copy predates the merge.
    func uploadSession(_ session: HRVSession) async {
        guard cloudUploadsAllowed, archive.hasCompleteIndexes else { return }
        // Short-circuit when the CloudKit schema is known not to be in
        // production. Without this, every completed recording triggers a
        // save that's guaranteed to fail with the same error.
        guard !schemaUnavailable else { return }
        guard Self.takesDirectUpload(session) else { return }
        heldBackByServer[archive.archivedId(of: session.id)] = nil
        await syncSerializer.run { [self] in
            guard cloudUploadsAllowed, !schemaUnavailable, archive.hasCompleteIndexes, await accountGuard.confirmAccount() == .confirmed else { return }
            let sessionId = archive.archivedId(of: session.id)
            if sessionId != session.id { state.markRemoved(sessionId) }
            // Skip if already uploaded
            guard !state.uploadedSessionIds.contains(sessionId) else { return }
            await uploadOne(sessionId)
        }
    }

    /// Whether the direct upload takes `session` at all (`uploadSession`): a
    /// complete session, or a workout carrying its metadata in any state, and
    /// never one read out of Apple Health whole, which stays on this device
    /// (the push marks it local-only when it reaches it).
    static func takesDirectUpload(_ session: HRVSession) -> Bool {
        let isWorkoutWithData = session.sessionType == .workout && session.workoutMetadata != nil
        return (session.state == .complete || isWorkoutWithData) && !CloudSessionPayload.isHealthKitSourced(session)
    }

    /// Routes through the SANITIZED off-main builder
    /// (`buildSessionRecord` via `prepareUploadOffMain`) rather than a
    /// separate record builder: a second builder drifts from the
    /// Guideline 5.1.3 HK-snapshot strip, so every FRESH recording
    /// uploads HealthKit-derived sleep/vitals data to iCloud while the batch
    /// push path strips it — the exact duplication-causes-drift bug class.
    /// Side benefit: the 1.5 MB encode+compress runs off the main actor.
    /// `prepareUploadOffMain` retrieves the just-archived copy by id
    /// (uploadSession is documented as "called after each archive write"),
    /// which is the same or fresher data than the in-memory parameter.
    private func uploadOne(_ sessionId: UUID) async {
        do {
            try await ensureZoneExists()
            guard let prepared = try await prepareUploadOffMain(sessionId: sessionId) else {
                debugLog("[CloudKit] Upload skipped — session \(sessionId.uuidString.prefix(8)) no longer in archive")
                return
            }
            let record = prepared.record
            defer { cleanupTempAsset(for: record) }
            try await saveUploadRecord(record, sessionId: sessionId)
        } catch is CloudUploadStopped, CloudAccountGuard.Halt.stopped {
            debugLog("[CloudKit] Upload of \(sessionId.uuidString.prefix(8)) not sent: sync was switched off or the account changed while it was prepared")
        } catch {
            await handleUploadError(error, sessionId: sessionId)
        }
    }

    /// Saves one prepared record. A conflict is resolved here, with the fields
    /// this device tried to write; any other error is rethrown to the caller.
    /// A save that returns once the account is no longer confirmed (sync
    /// stopped meanwhile and reset the bookkeeping, or the account changed)
    /// marks nothing.
    private func saveUploadRecord(_ record: CKRecord, sessionId: UUID) async throws {
        do {
            let saved = try await saveUpload(record)
            guard isAccountConfirmed else { return }
            state.markUploaded(sessionId)
            state.noteRecordVersion(saved.recordChangeTag, of: sessionId)
            trashRestore.clear(sessionId)
            await state.saveSyncStateAsync()
        } catch let error as CKError where error.code == .serverRecordChanged {
            await resolveDirectConflict(error, record: record, sessionId: sessionId)
        }
    }

    /// With iCloud Sync off, records uploaded while it was on still hold the
    /// Apple Health readings earlier builds sent. Rewrite them in place, a
    /// batch each time `performFullSyncIfNeeded` runs with sync off (every
    /// foreground activation; an account check and, once the list is done, an
    /// empty pass), without uploading anything new: the session records
    /// (`CloudHealthScrubCoordinator.scrubInPlace`) and the settings record
    /// (`CloudKitSettingsSync.scrubStoredRecord`). Needs the iCloud account
    /// the records were uploaded to (`CloudAccountGuard.confirmAccount`);
    /// without it nothing is read or written, and a different account found
    /// here resets the bookkeeping before the user turns sync on for it.
    func scrubHealthReadingsWhileSyncOff() async {
        guard settings.hasCompletedOnboarding, !schemaUnavailable else { return }
        var confirmed = false
        await syncSerializer.run { [self] in
            confirmed = await accountGuard.confirmAccount() == .confirmed
            guard confirmed else { return }
            await healthScrub.scrubInPlace()
        }
        guard confirmed else { return }
        await settingsSync.scrubStoredRecord(keepingOutHealthFilledFrom: settings)
    }

    /// Re-save a record that lost a revision race on the direct upload path.
    ///
    /// Simply marking the record uploaded here would be wrong: CloudKit
    /// reports `.serverRecordChanged` because the save did NOT happen, so the
    /// server would keep its older contents while local state claimed success. This
    /// path is reached by `forceReuploadSession` after a reanalysis — the one
    /// caller whose entire purpose is replacing what the server already holds.
    ///
    /// The batch push's resolution (`resolveConflict`) decides it — a server
    /// tombstone wins unless this is a Trash restore, otherwise this device's
    /// fields go over the server's record, edited-later wins — and the
    /// outcome is then persisted, as this path saves state after every upload.
    private func resolveDirectConflict(
        _ error: CKError, record: CKRecord, sessionId: UUID
    ) async {
        _ = await resolveConflict(error, prepared: PreparedUpload(record: record), sessionId: sessionId)
        await state.saveSyncStateAsync()
    }

    /// The batch push's handling (`handleSaveFailure`), so a deleted zone
    /// stops sync here too instead of queueing a retry, then the queue is
    /// saved as this path saves state after every upload.
    private func handleUploadError(_ error: Error, sessionId: UUID) async {
        _ = await handleSaveFailure(error, sessionId: sessionId)
        await state.savePendingQueueAsync()
    }

    /// Force re-upload a session that was previously uploaded (e.g., after a repair).
    /// Stamps the edit, so devices holding the session take this copy, and unmarks it.
    ///
    /// `stampingEdit: false` is for a rewrite no one asked for (a rescore, a
    /// repair): the copy goes up with the stamp it has. Stamped, a device's
    /// automatic rewrite of a copy it had not yet pulled another device's
    /// edit into would count as newer than that edit and replace it
    /// everywhere. Unstamped it still reaches the devices holding the same
    /// edit, by the record's new version (`CloudKitSessionFreshness.onTie`),
    /// and yields to a newer edit, which the pull then brings here.
    ///
    /// The unmark is `markSessionsForReupload`'s, which waits in
    /// `syncSerializer`: a push or upload of the same session already in
    /// flight, with a record built before the change, finishes first, and its
    /// `markUploaded` cannot land after the unmark and turn the upload below
    /// away. The request is on disk from the start, so a kill while it waits
    /// leaves it for the next launch.
    func forceReuploadSession(_ session: HRVSession, stampingEdit: Bool = true) async {
        archive.noteReuploadIntent([session.id])
        if stampingEdit { await CloudKitSessionFreshness.stampEdit(of: session.id, in: archive) }
        await markSessionsForReupload([session.id])
        await uploadSession(session)
    }

    /// `forceReuploadSession` for a rewrite no one asked for (a rescore, a
    /// repair): the copy goes up with the edit stamp it has.
    func reuploadRewrite(_ session: HRVSession) async {
        await forceReuploadSession(session, stampingEdit: false)
    }

    /// Mark a batch of sessions as needing re-upload. Called after migrations
    /// that rewrite a session file in place (e.g. `relinkSameNightSessions`) —
    /// the local copy is now out of sync with what CloudKit holds and will
    /// silently diverge across devices until these sessions are re-uploaded.
    /// The sessions themselves aren't uploaded here; the next sync pass picks
    /// them up via the normal `pushPendingSessions` path.
    ///
    /// Takes every request the archive keeps on disk as well
    /// (`ReuploadRequestJournal`), including those a killed launch left, and
    /// settles them only once the sync state carrying them is saved.
    func markSessionsForReupload(_ ids: Set<UUID>) async {
        await syncSerializer.run { [self] in
            let requested = archive.state.reuploadRequests.pending
            let marked = ids.union(requested.keys)
            guard !marked.isEmpty else { return }
            for id in marked { state.markRemoved(id) }
            await state.saveSyncStateAsync()
            if state.isLoaded, !state.hasUnsavedBookkeeping { archive.state.reuploadRequests.settle(requested) }
            debugLog("[CloudKit] Marked \(marked.count) sessions for re-upload after a local change")
        }
    }

    /// Upload a soft-delete flag for a session. Called when Archive.delete() runs.
    ///
    /// A tombstone is a write to iCloud, so it waits for the same consent as
    /// an upload (`cloudUploadsAllowed`: nothing before onboarding's iCloud
    /// choice), for the confirmed account and for a readable archive index
    /// (`SessionArchive.hasCompleteIndexes`). One held back stays in the
    /// archive's deleted list, and the full sync writes it
    /// (`reconcileLocalDeletions`).
    func uploadDeletion(_ sessionId: UUID) async {
        guard cloudUploadsAllowed, archive.hasCompleteIndexes else { return }

        await syncSerializer.run { [self] in
            guard cloudUploadsAllowed, archive.hasCompleteIndexes, await accountGuard.confirmAccount() == .confirmed else { return }
            await deletion.performUploadDeletion(sessionId: sessionId)
        }
    }
}
