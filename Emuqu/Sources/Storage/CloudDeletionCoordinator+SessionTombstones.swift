// Per-session tombstones: writing this device's deletion of a session to
// iCloud, confirming it, and re-sending the deletions not yet confirmed.

import CloudKit
import Foundation

extension CloudDeletionCoordinator {
    /// Write this device's deletion of the session to iCloud
    /// (`flagRecordDeleted`) and, once it is there, record it as confirmed
    /// (`noteDeletionConfirmed`). A restore made on another device since is
    /// adopted instead (`yieldToRestore`). A failure is logged and left for
    /// the next full sync (`reconcileLocalDeletions`). An account change or
    /// an abandoned sync during the fetch stops it before anything is written
    /// or recorded (`requireAccountStillConfirmed`); the deletion stays to be
    /// sent by the next sync for the right account.
    ///
    /// A deletion is queued (behind a running sync, or as a task) and runs
    /// later, so it is checked again when it runs and once more before the
    /// write (`isStillDeletedHere`): one restored from the Trash in between
    /// writes nothing, and the restore's own upload goes up instead.
    func performUploadDeletion(sessionId: UUID) async {
        guard !manager.schemaUnavailable else { return }
        guard isStillDeletedHere(sessionId) else { return noteDeletionWithdrawn(sessionId) }
        do {
            try await manager.ensureZoneExists()
            try await writeAndConfirmDeletion(sessionId)
        } catch is DeletionWithdrawn {
            noteDeletionWithdrawn(sessionId)
        } catch CloudAccountGuard.Halt.stopped {
            debugLog("[CloudKit] Delete sync for \(sessionId.uuidString.prefix(8)) stopped: the account changed or the sync was abandoned", level: .info)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            // The zone was deleted: no tombstone is written into a recreated
            // one, and sync stops for the user to opt in again.
            debugLog("[CloudKit] Delete sync found the zone gone (\(error.code.rawValue)) for \(sessionId.uuidString.prefix(8))", level: .warning)
            _ = await manager.accountGuard.zoneWasDeleted()
        } catch {
            noteDeletionFailed(error, sessionId: sessionId)
        }
    }

    /// The tombstone written and recorded as confirmed, or, when a restore
    /// on another device stands, nothing written (`yieldToRestore`).
    private func writeAndConfirmDeletion(_ sessionId: UUID) async throws {
        guard case let .written(at: writtenAt) = try await flagRecordDeleted(sessionId) else {
            return yieldToRestore(sessionId)
        }
        try requireAccountStillConfirmed()
        noteDeletionConfirmed(sessionId, writtenAt: writtenAt)
    }

    /// Whether the deletion a queued tombstone write stands for still holds:
    /// the session is marked deleted here and the archive does not hold it.
    /// A restore from the Trash drops the mark, so a deletion queued before
    /// it is withdrawn; a deletion made again since restores the mark.
    func isStillDeletedHere(_ sessionId: UUID) -> Bool {
        manager.archive.store.wasIntentionallyDeleted(sessionId) && !manager.archive.store.exists(sessionId)
    }

    /// The session was restored after its deletion was queued: no tombstone
    /// goes up, and nothing is recorded as sent.
    private func noteDeletionWithdrawn(_ sessionId: UUID) {
        debugLog("[CloudKit] Deletion of \(sessionId.uuidString.prefix(8)) not sent: the session was restored since it was queued", level: .info)
    }

    /// Thrown by a tombstone write that finds the session restored here
    /// while it waited for iCloud.
    struct DeletionWithdrawn: Error {}

    /// What writing a deletion to iCloud did: the tombstone is there, as of
    /// iCloud's own time for it, or a restore made since on another device
    /// stands and nothing was written.
    enum TombstoneWrite: Equatable {
        case written(at: Date?)
        case yielded
    }

    /// A failed deletion is retried next sync, which until then is not shown
    /// as up to date (`lastDeletionErrorMessage`). A record type missing from
    /// the production schema is found by the pull's query, which pauses sync
    /// (`CloudSchemaFault.containerSchema`).
    private func noteDeletionFailed(_ error: Error, sessionId: UUID) {
        // A deletion the stall watchdog abandoned reports nothing into the
        // next sync, which sends it again.
        guard !Task.isCancelled else { return }
        manager.lastDeletionErrorMessage = CloudSyncMessages.deletionsPending
        debugLog("[CloudKit] Delete sync failed for \(sessionId.uuidString.prefix(8)): \(error.localizedDescription)", level: .warning)
    }

    /// Another device restored the session after this one deleted it: no
    /// deletion is written over the restore. The local deletion stays until
    /// the pull, which follows in the same sync, writes the restored copy
    /// here (`SessionArchive.archiveRestoredFromAnotherDevice`), so a failed
    /// download leaves the session in this device's Trash. A session deleted
    /// forever here (`ForgottenSessions`) is never imported.
    private func yieldToRestore(_ sessionId: UUID) {
        debugLog("[CloudKit] \(sessionId.uuidString.prefix(8)) was restored on another device — leaving it to the pull", level: .info)
    }

    /// iCloud holds the deletion: it is recorded as confirmed, and the sync
    /// state forgets the session. A session deleted forever here then drops
    /// its deletion mark (`SessionArchive.forgetDeletedSession`), which no
    /// longer needs re-sending.
    ///
    /// The deletion's time here moves up to iCloud's time for the tombstone
    /// (`writtenAt`), the time every other device dates it by, so a restore
    /// made here later reads as newer on all of them whatever this device's
    /// clock says. A session restored while the write was under way keeps
    /// its restore queued, dated after the tombstone it replaces.
    private func noteDeletionConfirmed(_ sessionId: UUID, writtenAt: Date?) {
        guard isStillDeletedHere(sessionId) else {
            if let writtenAt { manager.trashRestore.keepRestore(sessionId, after: writtenAt) }
            return
        }
        if let writtenAt { manager.archive.store.raiseDeletionTime(sessionId, to: writtenAt) }
        Self.noteTombstoneConfirmed(sessionId, deletedAt: manager.archive.store.deletionTime(of: sessionId))
        manager.state.markDeleted(sessionId)
        manager.state.saveSyncState()
        guard ForgottenSessions.ids.contains(sessionId) else { return }
        do {
            try manager.archive.forgetDeletedSession(sessionId)
        } catch {
            debugLog("[CloudKit] Could not drop the deletion mark of \(sessionId.uuidString.prefix(8)): \(error)", level: .warning)
        }
    }

    /// Whether the deletion mark of a session deleted forever may be dropped:
    /// iCloud has confirmed the deletion (`confirmedTombstonesKey`), or iCloud
    /// holds nothing from this device (`iCloudMayHoldSessions`: no zone ever
    /// created, or the zone known gone). A stop for another account resets
    /// the zone flag and the last sync date but not that, so the first
    /// account's copy still gets the deletion. Until then the mark stays, and
    /// the full sync keeps sending the deletion.
    ///
    /// A confirmation counts only for the deletion it confirmed: it is kept
    /// no earlier than that deletion's time (`noteTombstoneConfirmed`), so a
    /// session restored and deleted again since has a later deletion time
    /// than the confirmation, and its new deletion is sent first.
    func tombstoneIsSettled(_ sessionId: UUID) -> Bool {
        let confirmedAt = UserDefaults.standard.dictionary(forKey: Self.confirmedTombstonesKey)?[sessionId.uuidString] as? Double
        let deletedAt = manager.archive.store.deletionTime(of: sessionId)?.timeIntervalSince1970
        let confirmed = confirmedAt.map { $0 >= (deletedAt ?? 0) } ?? false
        return confirmed || !manager.iCloudMayHoldSessions
    }

    /// Set `isDeleted` on the remote record, creating a tombstone record when
    /// the session was never uploaded in the first place.
    ///
    /// False, and nothing written, when the record says the session was
    /// restored from the Trash after this device deleted it. The full sync
    /// re-checks local deletions, so without this a restore on one phone
    /// was undone by the next sync of any other phone that had deleted it.
    private func flagRecordDeleted(_ sessionId: UUID) async throws -> TombstoneWrite {
        let recordID = CKRecord.ID(recordName: sessionId.uuidString, zoneID: manager.zoneID)
        do {
            let existingRecord = try await manager.privateDB.record(for: recordID)
            let deletedAt = manager.archive.store.deletionTime(of: sessionId)
            if TrashRestoreCoordinator.restoreIsNewer(existingRecord, thanDeletionAt: deletedAt) {
                return .yielded
            }
            // A deletion already in iCloud needs no second write, unless an older build left its payload on it.
            guard (existingRecord["isDeleted"] as? Int64) != 1 || existingRecord["sessionData"] != nil else {
                return .written(at: existingRecord.modificationDate)
            }
            existingRecord["isDeleted"] = 1 as CKRecordValue
            // A tombstone carries no recording. Keeping the encrypted payload
            // stored health data the user had deleted, and every device
            // re-downloaded it with each pull.
            existingRecord["sessionData"] = nil
            return .written(at: try await saveTombstone(existingRecord, of: sessionId))
        } catch let error as CKError where error.code == .unknownItem {
            return .written(at: try await saveNewTombstone(sessionId, recordID: recordID))
        }
    }

    /// A deletion for a record iCloud never had: written as a bare tombstone
    /// so other devices still learn of it. It adds a record, so it is written
    /// only while uploads are allowed, read at the write: sync turned off
    /// while deletions run leaves this one pending, like an abandoned sync.
    private func saveNewTombstone(_ sessionId: UUID, recordID: CKRecord.ID) async throws -> Date? {
        guard manager.cloudUploadsAllowed else { throw CloudAccountGuard.Halt.stopped }
        let record = CKRecord(recordType: manager.recordType, recordID: recordID)
        record["sessionId"] = sessionId.uuidString as CKRecordValue
        record["isDeleted"] = 1 as CKRecordValue
        record["startDate"] = Date() as CKRecordValue // Placeholder
        return try await saveTombstone(record, of: sessionId)
    }

    /// Writes a tombstone, only while the account it was checked against is
    /// still the one signed in (`requireAccountStillConfirmed`) and the
    /// session is still deleted here: the fetch before the write suspends,
    /// and a restore made meanwhile must not be deleted again
    /// (`DeletionWithdrawn`). Returns iCloud's time for the saved record.
    private func saveTombstone(_ record: CKRecord, of sessionId: UUID) async throws -> Date? {
        try requireAccountStillConfirmed()
        guard isStillDeletedHere(sessionId) else { throw DeletionWithdrawn() }
        return try await manager.privateDB.save(record).modificationDate
    }

    /// The account the deletion was checked against is still the one signed
    /// in, and the sync it runs in was not abandoned by the stall watchdog:
    /// the fetch before a tombstone's write suspends, and a write after an
    /// account change would land in the other account's zone while this
    /// one's deletion was recorded as sent. Throws `Halt.stopped` otherwise.
    private func requireAccountStillConfirmed() throws {
        guard manager.isAccountConfirmed, !Task.isCancelled else { throw CloudAccountGuard.Halt.stopped }
    }

    /// Re-check this device's deletions against iCloud: a deletion that never
    /// landed is written, and a restore made on another device since is
    /// adopted (`flagRecordDeleted`). The deleted list only grows, so a
    /// deletion iCloud has confirmed is re-checked once a day
    /// (`tombstoneRecheckInterval`), not on every sync: one fetch per deleted
    /// session per sync is hundreds of round-trips for a long-time user.
    ///
    /// Not a serial for-loop awaiting each delete in turn: at ~150 ms a
    /// network round-trip, 53 deletions add 8 s to a full sync. CloudKit handles parallel ops in a single
    /// zone fine; this runs with a bounded concurrency of 6 so we don't
    /// hammer the zone's per-second rate limit. Each delete fails
    /// independently — no shared throw. A cancelled sync (the stall watchdog
    /// fired), or one whose iCloud account is no longer confirmed, starts no
    /// further deletions.
    ///
    /// Lock-safe copy via `deletedIds` — the raw `deletedSessionIds` set
    /// is mutated under `archiveLock` (delete / restore / tombstone
    /// paths); reading it unlocked would race those writers.
    ///
    /// First, the iCloud live backups of deleted sessions, and of sessions
    /// deleted forever, whose delete failed are deleted again
    /// (`CloudKitLiveBackupManager.retryAwaitingDeletion`), and those of
    /// sessions archived here and already in iCloud, which the backup no
    /// longer protects.
    ///
    /// Writes nothing before onboarding's iCloud choice
    /// (`cloudUploadsAllowed`): a tombstone is a write to iCloud like an
    /// upload. The deletions stay listed and go up once it is allowed.
    func reconcileLocalDeletions() async {
        manager.lastDeletionErrorMessage = nil
        guard manager.cloudUploadsAllowed else { return }
        let deleted = manager.archive.store.deletedIds
        let archivedAndInCloud = manager.state.uploadedSessionIds.filter { manager.archive.store.exists($0) }
        await manager.liveBackup.retryAwaitingDeletion(among: deleted.union(ForgottenSessions.ids).union(archivedAndInCloud))
        let due = Self.tombstonesDue(among: deleted)
        guard !due.isEmpty else { return }
        debugLog("[CloudKit] Reconciling \(due.count) local deletions to iCloud")
        await withTaskGroup(of: Void.self) { group in
            var iterator = due.makeIterator()
            for _ in 0 ..< Self.maxConcurrentDeletions {
                addDeletionTask(to: &group, from: &iterator)
            }
            // Each finished deletion is progress: on a slow network this
            // phase alone outlasted the watchdog.
            while await group.next() != nil {
                manager.noteSyncProgress()
                addDeletionTask(to: &group, from: &iterator)
            }
        }
    }

    private func addDeletionTask(to group: inout TaskGroup<Void>, from iterator: inout Set<UUID>.Iterator) {
        guard !Task.isCancelled, manager.isAccountConfirmed, let sessionId = iterator.next() else { return }
        let syncManager = manager
        group.addTask { await syncManager.deletion.performUploadDeletion(sessionId: sessionId) }
    }

    private static let maxConcurrentDeletions = 6

    /// When each deletion was last confirmed in iCloud, keyed by session id.
    static let confirmedTombstonesKey = "cloudkit.confirmedTombstones"
    private static let tombstoneRecheckInterval: TimeInterval = 86_400

    /// The deletions not confirmed within `tombstoneRecheckInterval`. Entries
    /// for sessions no longer deleted (restored, or purged) are dropped.
    private static func tombstonesDue(among deleted: Set<UUID>) -> Set<UUID> {
        let stored = UserDefaults.standard.dictionary(forKey: confirmedTombstonesKey) as? [String: Double] ?? [:]
        let confirmed = stored.filter { entry in UUID(uuidString: entry.key).map { deleted.contains($0) } ?? false }
        if confirmed.count != stored.count {
            UserDefaults.standard.set(confirmed, forKey: confirmedTombstonesKey)
        }
        let cutoff = Date().timeIntervalSince1970 - tombstoneRecheckInterval
        return deleted.filter { (confirmed[$0.uuidString] ?? 0) < cutoff }
    }

    /// The session was restored: iCloud's confirmation of its earlier
    /// deletion says nothing about a deletion made after the restore, so it
    /// is dropped, and that deletion is sent before its mark can be.
    static func forgetTombstoneConfirmation(of sessionId: UUID) {
        guard var confirmed = UserDefaults.standard.dictionary(forKey: confirmedTombstonesKey),
              confirmed.removeValue(forKey: sessionId.uuidString) != nil else { return }
        UserDefaults.standard.set(confirmed, forKey: confirmedTombstonesKey)
    }

    /// Kept no earlier than the deletion it confirms (`deletedAt`, raised to
    /// iCloud's time for the tombstone), whatever this device's clock says.
    private static func noteTombstoneConfirmed(_ sessionId: UUID, deletedAt: Date?) {
        var confirmed = UserDefaults.standard.dictionary(forKey: confirmedTombstonesKey) ?? [:]
        confirmed[sessionId.uuidString] = max(Date(), deletedAt ?? .distantPast).timeIntervalSince1970
        UserDefaults.standard.set(confirmed, forKey: confirmedTombstonesKey)
    }
}
