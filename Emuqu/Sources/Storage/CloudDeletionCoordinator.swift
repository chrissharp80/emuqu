import CloudKit
import Foundation

/// Removing remote data — the zone wipe behind "Delete All My Data"
/// (GDPR / App Store), which removes every remote record the app has ever
/// created. The per-session tombstones a deletion on this device writes are
/// in `CloudDeletionCoordinator+SessionTombstones.swift`.
///
/// A distinct job with three entry points, like `CloudPullCoordinator`. It
/// reads the manager's members (`privateDB`, `zoneID`, `state`, the
/// zone-recreation path) through one explicit reference, so they never look
/// like this type's own state.
@MainActor
struct CloudDeletionCoordinator {
    let manager: CloudKitSyncManager

}

extension CloudDeletionCoordinator {
    // MARK: - Remote Deletion (GDPR / App Store)

    /// Every custom zone this app writes to the private database. Deleting
    /// these removes every remote record the app has ever created:
    ///   • "HRVSessions" — HRVSession records AND the "RawBackup"
    ///     live-recording backups (`CloudKitLiveBackupManager` shares this
    ///     zone).
    ///   • "UserSettings" — the `CloudKitSettingsSync` "primary" record.
    private var allCustomZoneIDs: [CKRecordZone.ID] {
        [
            manager.zoneID,
            CKRecordZone.ID(zoneName: "UserSettings", ownerName: CKCurrentUserDefaultName)
        ]
    }

    /// Delete ALL of this app's data from the user's private CloudKit
    /// database by deleting the custom zones outright (zone deletion
    /// removes every record inside, server-side, in one round-trip).
    /// Called by the "Delete All My Data" purge flow (GDPR Art. 17 /
    /// App Store — the flow must offer true remote deletion, not
    /// just local-state reset).
    ///
    /// Deliberately NOT guarded on `iCloudSyncEnabled` — a user who synced
    /// in the past and has since turned sync OFF still has remote records
    /// to remove, and they're asking us to delete them. Also NOT guarded
    /// on `schemaUnavailable` — that flag means record *types* are missing
    /// from the production schema; zone deletion is still valid, and a
    /// zone that doesn't exist counts as success below.
    ///
    /// Serialized via `syncSerializer` so it cannot interleave with an
    /// in-flight push/pull (which could otherwise recreate the zone
    /// mid-deletion via `ensureZoneExists`/`recreateZoneAfterNotFound`).
    ///
    /// On success: resets local sync state, clears the sanitize-drip
    /// bookkeeping (a future re-enable must start clean — those record
    /// ids no longer exist remotely), and returns `.deleted`. Otherwise it
    /// logs and returns why nothing was deleted (`RemoteDeletionOutcome`),
    /// which the purge reports to the user.
    func deleteAllRemoteData() async -> RemoteDeletionOutcome {
        var deleted = RemoteDeletionOutcome.failed
        await manager.syncSerializer.run { [self] in
            deleted = await performDeleteAllRemoteData()
        }
        return deleted
    }

    /// The remote wipe caps its round-trip with the same timeout race the
    /// full-sync body uses — a wedged CloudKit call here would otherwise pin
    /// the purge UI forever AND block the local wipe that runs after this
    /// returns (the local wipe must proceed regardless of network). 30 s
    /// covers a slow single zone-modify operation; anything longer is hung and
    /// surfaces as "retry on network".
    ///
    /// Once the wipe lands (or nothing existed), local bookkeeping is reset so
    /// a future re-enable starts from scratch, and iCloud Sync is turned off
    /// with the recorded account forgotten: the user asked for their iCloud
    /// data to be deleted, so nothing recreates the zones or uploads again
    /// until they turn sync on, the same rule a deletion found by a sync
    /// follows (`CloudAccountGuard.zoneWasDeleted`). `resetLocalSyncState`
    /// also clears `zoneCreated` and sets `syncState = .idle`.
    ///
    /// Zones are deleted only in an account this device may delete from
    /// (`mayDeleteInSignedInAccount`); in a different account the remote
    /// step deletes nothing and returns `.differentAccount`, and the purge
    /// tells the user to sign into the account this device used and run it
    /// again. The account check runs inside the same cap
    /// (`CloudSyncConstants.remoteDeletionTimeoutSec`).
    private func performDeleteAllRemoteData() async -> RemoteDeletionOutcome {
        let zoneNames = allCustomZoneIDs.map(\.zoneName).joined(separator: ", ")
        let attempt = await manager.withTimeoutResult(seconds: CloudSyncConstants.remoteDeletionTimeoutSec) { () async throws -> RemoteDeletionOutcome in
            switch await self.mayDeleteInSignedInAccount() {
            case .mayDelete: return try await self.deleteCustomZonesOnce() ? .deleted : .failed
            case .differentAccount: return .differentAccount
            case .unavailable: return .failed
            }
        }
        let outcome = Self.remoteDeletionOutcome(attempt)
        guard outcome == .deleted else { return outcome }
        manager.settingsManager.settings.iCloudSyncEnabled = false
        CloudAccountIdentity.forgetLastSynced()
        manager.resetLocalSyncState()
        manager.forgetICloudSessions()
        clearSanitizeDripState()
        forgetConfirmedTombstones()
        debugLog("[CloudKit] Remote deletion complete — zones [\(zoneNames)] removed from private DB; sync turned off, local sync manager.state reset")
        return .deleted
    }

    /// What the remote step of "Delete All My Data" did.
    enum RemoteDeletionOutcome: Equatable, Sendable {
        /// The app's zones are gone from the account this device used.
        case deleted
        /// Nothing was deleted: the signed-in iCloud account is not one this
        /// device may delete from (`mayDeleteInSignedInAccount`). Running it
        /// again succeeds only once the user signs into the account this
        /// device used.
        case differentAccount
        /// Nothing was deleted: iCloud could not be reached, the account
        /// could not be checked, or the deletion failed or timed out.
        case failed
    }

    /// The account check's answer: deletion may go ahead, the signed-in
    /// account is a different one, or the account could not be checked.
    private enum AccountCheck: Equatable, Sendable {
        case mayDelete, differentAccount, unavailable
    }

    /// Whether "Delete All My Data" may delete the app's zones in the
    /// signed-in iCloud account: the account check passes
    /// (`CloudAccountGuard.confirmAccount`, which adopts an unrecorded account
    /// as a sync would) or finds sync stopped, and the signed-in account is
    /// the one this device last synced with, or this device has synced with
    /// none and sync was not stopped for a different account
    /// (`CloudAccountIdentity.mayDeleteRemoteData`). The last-synced account
    /// is read before the check, which may forget or adopt one.
    /// `.differentAccount` when the check finds a different account (and
    /// resets the bookkeeping) or the signed-in account is not one this
    /// device may delete from; `.unavailable` when the account cannot be
    /// checked.
    private func mayDeleteInSignedInAccount() async -> AccountCheck {
        let lastSynced = CloudAccountIdentity.lastSyncedAccount
        let stopReason = CloudAccountIdentity.stopReason
        let current: String?
        switch await manager.accountGuard.confirmAccount() {
        case .confirmed:
            // Confirmed this launch: the recorded account is the signed-in one.
            current = CloudAccountIdentity.recordedAccount
        case .stopped:
            current = await signedInAccount()
        case .unavailable:
            return Self.skipped(.unavailable, because: "could not be checked")
        case .differentAccount:
            return Self.skipped(.differentAccount, because: "is not the one this device synced with")
        }
        guard let current else { return .unavailable }
        guard CloudAccountIdentity.mayDeleteRemoteData(in: current, lastSynced: lastSynced, stopReason: stopReason) else {
            return Self.skipped(.differentAccount, because: "is not the one this device last synced with")
        }
        return .mayDelete
    }

    /// `check`, logging that the remote deletion was skipped because the
    /// signed-in iCloud account `reason`.
    private static func skipped(_ check: AccountCheck, because reason: String) -> AccountCheck {
        debugLog("[CloudKit] Remote deletion skipped — the signed-in iCloud account \(reason)", level: .warning)
        return check
    }

    /// The signed-in account's `userRecordID().recordName`, or nil when it
    /// cannot be fetched.
    private func signedInAccount() async -> String? {
        do {
            return try await manager.container.userRecordID().recordName
        } catch {
            debugLog("[CloudKit] Could not check the iCloud account: \(error.localizedDescription)", level: .warning)
            return nil
        }
    }

    /// Forget which deletions iCloud confirmed: they describe zones that are
    /// gone, or another account's.
    func forgetConfirmedTombstones() {
        UserDefaults.standard.removeObject(forKey: Self.confirmedTombstonesKey)
    }

    /// The remote step's outcome from the timed attempt. A zone-already-gone
    /// error counts as deleted: the remote data the user asked us to delete
    /// doesn't exist, which IS the requested end state. Any other error,
    /// the timeout among them, is `.failed`.
    private static func remoteDeletionOutcome(_ attempt: Result<RemoteDeletionOutcome, Error>) -> RemoteDeletionOutcome {
        switch attempt {
        case let .success(outcome):
            return outcome
        case let .failure(error):
            guard isZoneAlreadyGoneError(error) else {
                debugLog("[CloudKit] Remote deletion failed: \(error.localizedDescription)", level: .error)
                return .failed
            }
            return .deleted
        }
    }

    /// One zone-modify round-trip deleting both custom zones. MainActor-
    /// isolated like every other CK call in this class (the async save
    /// suspends, never blocks). Returns false on a real per-zone failure;
    /// a zone that's already gone counts as deleted.
    private func deleteCustomZonesOnce() async throws -> Bool {
        let (_, deleteResults) = try await manager.privateDB.modifyRecordZones(
            saving: [],
            deleting: allCustomZoneIDs
        )
        for (zone, result) in deleteResults {
            if case let .failure(error) = result, !Self.isZoneAlreadyGoneError(error) {
                debugLog("[CloudKit] Remote deletion failed for zone \(zone.zoneName): \(error.localizedDescription)", level: .error)
                return false
            }
        }
        return true
    }

    /// Clear the Guideline 5.1.3 sanitize-drip bookkeeping. After a remote
    /// wipe the drip's remaining-id list refers to records that no longer
    /// exist; leaving it behind would make a future sync re-enable churn
    /// through pointless re-marks. Internal (not private) for unit tests.
    func clearSanitizeDripState() {
        manager.healthScrub.clear()
    }

    /// True when `error` means the zone we tried to delete doesn't exist —
    /// `.zoneNotFound` / `.userDeletedZone`, directly or wrapped in a
    /// batch `.partialFailure`. For a deletion, "already gone" is success.
    static func isZoneAlreadyGoneError(_ error: Error) -> Bool {
        guard let ckError = error as? CKError else { return false }
        switch ckError.code {
        case .zoneNotFound, .userDeletedZone:
            return true
        case .partialFailure:
            guard let partial = ckError.partialErrorsByItemID, !partial.isEmpty else { return false }
            return partial.values.allSatisfy { isZoneAlreadyGoneError($0) }
        default:
            return false
        }
    }
}
