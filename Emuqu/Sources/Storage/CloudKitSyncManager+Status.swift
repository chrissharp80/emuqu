// What the sync state reads as for Settings and the dashboard: uploaded, waiting,
// failed, held back and quarantined counts, whether it is up to date, and the
// user-facing text of a CloudKit error.

import CloudKit
import Combine
import CryptoKit
import Foundation
import os
import UIKit

@MainActor
extension CloudKitSyncManager {
    /// Has this session been uploaded to iCloud? O(1) set lookup.
    func isUploaded(_ sessionId: UUID) -> Bool {
        state.uploadedSessionIds.contains(sessionId)
    }

    /// Is this session currently queued for a retry upload?
    func isPendingRetry(_ sessionId: UUID) -> Bool {
        state.pendingUploadIds.contains(sessionId)
    }

    /// Count of sessions whose upload has failed and is awaiting retry.
    /// Used by the dashboard to show "N syncs pending" status.
    var pendingUploadCount: Int {
        state.pendingUploadIds.count
    }

    /// Sessions this device should have in iCloud and does not: everything
    /// archived or queued, minus what is uploaded, quarantined (shown in
    /// Troubleshooting, `quarantinedCount`) or kept on this device
    /// (`CloudKitSyncState.markLocalOnly`). What the push works through, and
    /// what has to be empty before a sync counts as up to date. While the
    /// uploaded set is unknown (`CloudKitSyncState.uploadedSetUnknown`) only
    /// the queued sessions are: an archived session waits for the listing
    /// that rebuilds the set.
    var outstandingUploadIds: Set<UUID> {
        let candidates = state.uploadedSetUnknown
            ? state.pendingUploadIds
            : Set(archive.store.entries.map(\.sessionId)).union(state.pendingUploadIds)
        return candidates
            .subtracting(state.uploadedSessionIds)
            .subtracting(state.quarantinedSessionIds)
            .subtracting(state.localOnlySessionIds)
            .subtracting(heldBackByServer.keys)
    }

    /// How many sessions still wait to go up (`outstandingUploadIds`).
    var uploadsWaitingCount: Int {
        outstandingUploadIds.count
    }

    /// Sessions still waiting to go up (`outstandingUploadIds`) whose last
    /// upload failed (`CloudKitSyncState.uploadFailureCounts`): the ones
    /// Settings warns may not reach iCloud. One waiting because its upload
    /// has not run yet, or is running now (each save is uploaded after it is
    /// written, `uploadSession`), has not failed. Failure counts live in
    /// memory, so after a relaunch a session counts here again once a retry
    /// fails.
    var failedUploadsWaitingCount: Int {
        outstandingUploadIds.filter { (state.uploadFailureCounts[$0] ?? 0) > 0 }.count
    }

    /// Whether Settings may say "Up to date": no sync running or failed,
    /// the archive's index loaded (an index that did not load lists none of
    /// the sessions the push should cover), nothing waiting to go up, and no
    /// record in iCloud waiting for its key to come down
    /// (`recordsAwaitingKeyCount`).
    var isUpToDate: Bool {
        syncState == .idle && archive.hasCompleteIndex && uploadsWaitingCount == 0 && recordsAwaitingKeyCount == 0
            && heldBackByServer.isEmpty
    }

    /// How many sessions iCloud refused and this iPhone holds (`heldBackByServer`).
    var heldBackCount: Int {
        heldBackByServer.count
    }

    /// Count of sessions QUARANTINED from sync due to a permanent prep failure
    /// (corrupt file / newer schema). Non-zero means data exists locally that
    /// cannot sync — surface it (Settings/Troubleshooting) so the user knows,
    /// rather than silently dropping it. Reversible via `retryQuarantined()`.
    var quarantinedCount: Int {
        state.quarantinedSessionIds.count
    }

    /// The quarantined session IDs (for a Settings list / diagnostics).
    var quarantinedSessionIds: [UUID] {
        Array(state.quarantinedSessionIds)
    }

    /// User-initiated un-quarantine: clear the hold so the session(s) are
    /// re-attempted next sync (e.g. after the file is repaired, or to force a
    /// retry). Pass nil to clear all. Persists immediately.
    func retryQuarantined(_ sessionId: UUID? = nil) {
        state.clearQuarantine(sessionId)
        state.saveQuarantineQueue()
    }

    /// Total synced session count (for Settings summary).
    var uploadedCount: Int {
        state.uploadedSessionIds.count
    }

    /// Whether iCloud sync is enabled in user settings. It does not check the
    /// iCloud account or the container; failures there surface through
    /// `syncState`. Used to decide whether to show sync status UI or grey it out.
    var isCloudKitAvailable: Bool {
        settingsManager.settings.iCloudSyncEnabled
    }
}

extension CloudKitSyncManager {
    func cloudKitErrorMessage(_ error: Error) -> String {
        guard let ckError = error as? CKError else { return error.localizedDescription }
        switch ckError.code {
        case .networkFailure, .networkUnavailable: return CloudSyncMessages.noInternet
        case .quotaExceeded: return CloudSyncMessages.storageFull
        case .notAuthenticated: return CloudSyncMessages.notSignedIn
        case .requestRateLimited:
            return CloudSyncMessages.rateLimited(retryAfter: ckError.userInfo[CKErrorRetryAfterKey] as? Double)
        default:
            return ckError.localizedDescription
        }
    }
}
