import CloudKit
import Foundation

/// What a failed session save means for the push, read from its
/// `CKError.Code` (CKError.h). A conflict and a zone that is gone are
/// handled before this table is read, and a save refused for a field the
/// production schema lacks was sent again without it (`CloudOptionalFields`).
enum CloudErrorKind: Equatable {
    /// Retry this session on a later sync, with its backoff
    /// (`CloudKitSyncState.markFailed`). Also every code not listed here,
    /// so a code the SDK adds later keeps today's retry.
    case transient
    /// No session can be saved until `stop` resumes: the cycle ends and no
    /// session's failure count changes.
    case containerWide(PushStop)
    /// The server refused this session's record itself. It is held on the
    /// device and not tried again until it is edited or the app relaunches.
    case heldBack
    /// The save was cancelled; nothing is marked.
    case none

    static func of(_ error: Error, now: Date = Date()) -> CloudErrorKind {
        guard let ckError = error as? CKError else { return .transient }
        if let stop = PushStop.forCode(ckError.code, retryAfter: ckError.retryAfterSeconds, now: now) {
            return .containerWide(stop)
        }
        return byRecordCode(ckError.code)
    }

    /// The kinds that are about this session or about nothing.
    private static func byRecordCode(_ code: CKError.Code) -> CloudErrorKind {
        switch code {
        case .limitExceeded, .permissionFailure, .invalidArguments, .serverRejectedRequest, .constraintViolation:
            return .heldBack
        case .operationCancelled:
            return .none
        default:
            if code == .internalError {
                debugLog("[CloudKit] Save failed with CKError.internalError; retried next sync", level: .error)
            }
            return .transient
        }
    }
}

/// A stop on every upload, from one failed save (`CloudErrorKind.containerWide`).
/// Held in memory: a relaunch clears it, so the worst case after a
/// relaunch is the retry every sync made before.
struct PushStop: Equatable {
    enum Cause: Equatable { case serverBusy(retryAfter: Double?), storageFull, account, configuration }

    /// When uploads may run again. Every condition is read at the next sync
    /// or account change; nothing waits on a timer.
    enum Resume: Equatable {
        /// The server's `CKErrorRetryAfterKey` has passed.
        case after(Date)
        /// The next sync starts.
        case nextSync
        /// The iCloud account changes (`CloudAccountChangeHandler`, CKError.h
        /// on `.notAuthenticated` / `.accountTemporarilyUnavailable`).
        case accountChange
        /// The app relaunches.
        case nextLaunch
    }

    let cause: Cause
    let resume: Resume

    /// Codes that stop every upload, and when each resumes. A missing
    /// retry-after resumes at the next sync, not after an invented wait.
    static func forCode(_ code: CKError.Code, retryAfter: Double?, now: Date) -> PushStop? {
        switch code {
        case .serviceUnavailable, .requestRateLimited:
            let resume: Resume = retryAfter.map { .after(now.addingTimeInterval($0)) } ?? .nextSync
            return PushStop(cause: .serverBusy(retryAfter: retryAfter), resume: resume)
        case .quotaExceeded:
            return PushStop(cause: .storageFull, resume: .nextSync)
        case .notAuthenticated, .accountTemporarilyUnavailable, .managedAccountRestricted:
            return PushStop(cause: .account, resume: .accountChange)
        case .incompatibleVersion, .missingEntitlement, .badContainer, .badDatabase:
            return PushStop(cause: .configuration, resume: .nextLaunch)
        default:
            return nil
        }
    }

    /// Whether the stop still holds at `now`, inside a sync.
    func holds(at now: Date) -> Bool {
        guard case let .after(date) = resume else { return true }
        return now < date
    }

    /// Whether the stop is still in force when a new sync starts at `now`.
    func survivesSyncStart(at now: Date) -> Bool {
        resume != .nextSync && holds(at: now)
    }

    /// What Settings shows while the stop holds.
    var message: String {
        switch cause {
        case let .serverBusy(retryAfter): CloudSyncMessages.rateLimited(retryAfter: retryAfter)
        case .storageFull: CloudSyncMessages.storageFull
        case .account: CloudSyncMessages.notSignedIn
        case .configuration: CloudSyncMessages.backupUnavailableInThisVersion
        }
    }
}
