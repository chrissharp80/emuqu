// The Trash: restoring a deleted session, deleting for good with everything it
// exported to Apple Health, and the expiry once iCloud's restores have been read.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// A session the archive still holds as deleted cannot be put back (the
    /// archive refuses to write it), so the restore stops there and says so
    /// rather than rebuilding it only to have the write refused.
    ///
    /// The restore is marked under way until it ends, so the Trash expiry
    /// does not delete for good a session being brought back.
    func restoreFromTrash(_ sessionId: UUID) async -> HRVSession? {
        recoveryService.beginRestore(sessionId)
        defer { recoveryService.endRestore(sessionId) }
        recoveryService.restoreFromTrash(sessionId)
        guard !archive.store.deletedIds.contains(sessionId) else {
            debugLog("[Recovery] Could not restore \(sessionId.uuidString.prefix(8)): it is still marked deleted", level: .error)
            recoveryService.restoreFromTrashFailed(sessionId)
            return nil
        }
        if let kept = restoreKeptSession(sessionId) { return kept }
        let restored = await recoverFromBackup(sessionId)
        if restored == nil { recoveryService.restoreFromTrashFailed(sessionId) }
        return restored
    }

    /// The deleted session's own file, put back as it was. Rebuilding from the
    /// raw backup is only for sessions deleted before the trash kept files.
    /// A night recorded or recovered again since the delete is linked to it,
    /// as the raw-backup restore does, so the night isn't counted twice.
    private func restoreKeptSession(_ sessionId: UUID) -> HRVSession? {
        let archive = self.archive
        guard var session = archive.store.trashedSession(sessionId) else { return nil }
        morning.supersedeSameNightSession(newSession: &session)
        do {
            try archive.archive(session, skipSameNightMerge: true)
        } catch {
            debugLog("[Recovery] Could not put back trashed session \(sessionId.uuidString.prefix(8)): \(error)", level: .error)
            return nil
        }
        archive.store.discardTrashed(sessionId)
        rawBackup.markAsArchived(sessionId)
        Task { await cloudSyncManager.forceReuploadSession(session) }
        Task { @MainActor in archiveSignal.notifyChanged() }
        return session
    }

    /// Deletes sessions from the Trash for good, and everything each
    /// exported to Apple Health: HRV, heart rate, resting heart rate, sleep
    /// and workouts (`HealthWriteAndObserve.removeExports`,
    /// `SessionRecoveryService.permanentlyDelete(_:removeHealthSamples:)`).
    @discardableResult
    func permanentlyDelete(_ ids: [UUID]) async -> TrashDeletionOutcome {
        await recoveryService.permanentlyDelete(ids) { id, span in
            await removeHealthExports(of: id, over: span)
        }
    }

    /// The launch's 90-day Trash expiry, run once iCloud's restores have been
    /// read (`TrashExpiryTrigger`): at once, or at the first pull of the
    /// launch that reads iCloud to its end with no error.
    func expireTrashOnceICloudIsRead() {
        trashExpiry.arm()
    }

    /// The expiry over the sessions expired now, listed off the main actor.
    func startTrashExpiry() {
        let archive = archive
        Task {
            let expired = await Task.detached(priority: .background) { archive.store.expiredDeletionIds() }.value
            await permanentlyDeleteExpired(expired)
        }
    }

    /// The 90-day Trash expiry: `permanentlyDelete(_:)` for each id still
    /// due when its turn comes (`SessionRecoveryService.isExpiryStillDue`).
    /// Nothing is deleted until iCloud's restores have been read this launch
    /// (`CloudKitSyncManager.mayExpireTrash`), and an entry a record left
    /// unread may restore is kept (`SessionRecoveryService.trashEntriesMayExpire`).
    @discardableResult
    func permanentlyDeleteExpired(_ ids: [UUID]) async -> TrashDeletionOutcome {
        guard cloudSyncManager.mayExpireTrash else {
            debugLog("[Recovery] Trash expiry held: iCloud has not been read whole this launch, and may hold a restore of an expired session", level: .info)
            return TrashDeletionOutcome()
        }
        let service = recoveryService
        return await service.permanentlyDelete(
            service.trashEntriesMayExpire(ids, unread: cloudSyncManager.state.unreadThisLaunch), stillDue: { service.isExpiryStillDue($0) },
            removeHealthSamples: { id, span in await self.removeHealthExports(of: id, over: span) }
        )
    }

    /// False (logged) when HealthKit could not delete all of them.
    private func removeHealthExports(of id: UUID, over span: ClosedRange<Date>) async -> Bool {
        do {
            try await healthWrites.removeExports(sessionId: id, from: span.lowerBound, to: span.upperBound)
            return true
        } catch {
            debugLog("[Recovery] Apple Health samples of \(id.uuidString.prefix(8)) could not all be deleted: \(error)", level: .error)
            return false
        }
    }
}
