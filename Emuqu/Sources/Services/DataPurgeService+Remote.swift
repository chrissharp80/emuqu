// The purge's first step: deleting the app's iCloud zones, and the error line for
// a remote deletion that deleted nothing.

import Foundation

@MainActor
extension DataPurgeService {
    /// Step 0, deliberately FIRST. `deleteAllRemoteData` runs through the sync
    /// serializer, so awaiting it here drains any in-flight push/pull before
    /// the local wipe (otherwise a mid-flight pull could re-archive remote
    /// sessions into the freshly cleared archive directory). A sync queued
    /// behind it runs after it with iCloud sync already off and `PurgeGate`
    /// closed (`purgeAllUserData`), so it uploads nothing. On success it
    /// also resets local sync state and clears the sanitize-drip bookkeeping.
    /// On failure the local wipe proceeds regardless — the user asked for
    /// deletion — and the report tells them to retry with connectivity, or,
    /// signed into an iCloud account other than the one this device used
    /// (`.differentAccount`), to sign into that account and run it again or
    /// remove the app's data from that account's iCloud storage. The
    /// account the retry may delete in (`CloudAccountIdentity.lastSyncedAccount`)
    /// and why sync was stopped survive the wipe (`defaultsKeepList`), so the
    /// retry is held to the same account however many times it runs.
    static func purgeRemote(
        cloudSync: CloudKitSyncManager, deleteRemote: (() async -> RemoteOutcome)?, errors: inout [String]
    ) async -> RemoteOutcome {
        let remote: RemoteOutcome
        if let deleteRemote {
            remote = await deleteRemote()
        } else {
            remote = await cloudSync.deletion.deleteAllRemoteData()
        }
        guard remote != .deleted else { return remote }
        errors.append(remoteFailure(remote))
        // The recorded account is swept with the other preferences; the
        // last-synced one is kept, so a later run deletes only there.
        CloudAccountIdentity.forget()
        return remote
    }

    /// The test seam the remote step runs: `outcome` when given, otherwise
    /// `deleted` with its false read as `.failed`; nil for neither.
    static func remoteStub(
        _ outcome: (() async -> RemoteOutcome)?, orBool deleted: (() async -> Bool)?
    ) -> (() async -> RemoteOutcome)? {
        if let outcome { return outcome }
        guard let deleted else { return nil }
        return { await deleted() ? .deleted : .failed }
    }

    /// The error line for a remote step that deleted nothing.
    private static func remoteFailure(_ remote: RemoteOutcome) -> String {
        let b = LanguageManager.appBundle
        return switch remote {
        case .differentAccount:
            String(localized: "iCloud: not deleted — this device is signed into a different iCloud account from the one it used for Emuqu. Sign into that account and run Delete All My Data again, or remove Emuqu's data from that account in its iCloud storage settings", bundle: b)
        case .deleted, .failed:
            String(localized: "iCloud: remote deletion failed — check internet + iCloud sign-in, then run Delete All My Data again", bundle: b)
        }
    }
}
