import CloudKit
import Foundation

/// What a CloudKit refusal says about the container's schema, read from the
/// error's code and the kind of request that drew it. The server's message
/// is logged, never read: it is free text, and nothing promises its wording.
///
/// CloudKit has no code for a missing record type, index or field
/// (`CKError.Code`). The codes that carry one also carry other faults, so
/// the request decides:
///
/// - A query the app wrote cannot fail with `unknownItem` ("the specified
///   record doesn't exist") or `invalidArguments` ("the request contains
///   invalid information") except when the container lacks its record type
///   or the index it sorts or filters on. That is `containerSchema`: no
///   sync can work this launch.
/// - A save refused with `serverRejectedRequest` ("CloudKit rejects the
///   request ... This error is nonrecoverable") or `invalidArguments` is
///   `refusedSave`. It is a schema fault only if the same save goes through
///   without the optional fields a newer build adds (`CloudOptionalFields`);
///   anything else is the record's own refusal (`CloudErrorKind.heldBack`).
/// - A `partialFailure` is judged by its per-item errors
///   (`partialErrorsByItemID`). In a custom zone CloudKit fails every other
///   item of the operation with `batchRequestFailed`, which says nothing.
enum CloudSchemaFault: Equatable {
    case none
    /// The record type or a query index is missing: no sync this launch.
    case containerSchema
    /// The server refused a save, which may be for an optional field.
    case refusedSave

    /// The kind of request the error came back from.
    enum Request: Equatable {
        case query
        case save
        /// A fetch by record ID, where `unknownItem` means only that the
        /// record is not there.
        case fetch
    }

    static func of(_ error: any Error, during request: Request) -> CloudSchemaFault {
        guard let ckError = error as? CKError else { return .none }
        if ckError.code == .partialFailure {
            return ofItems(in: ckError, during: request)
        }
        let fault = byCode(ckError.code, during: request)
        if fault != .none {
            debugLog("[CloudKit] \(request) refused, code \(ckError.code.rawValue): \(ckError.localizedDescription)", level: .warning)
        }
        return fault
    }

    /// The first fault among a partial failure's per-item errors.
    private static func ofItems(in error: CKError, during request: Request) -> CloudSchemaFault {
        let items = (error.partialErrorsByItemID ?? [:]).values
        let faults = items.lazy.map { of($0, during: request) }
        return faults.first { $0 != .none } ?? .none
    }

    private static func byCode(_ code: CKError.Code, during request: Request) -> CloudSchemaFault {
        switch (request, code) {
        case (.query, .unknownItem), (.query, .invalidArguments):
            return .containerSchema
        case (.save, .serverRejectedRequest), (.save, .invalidArguments):
            return .refusedSave
        default:
            return .none
        }
    }
}
