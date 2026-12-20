import Foundation

/// Why the push held a session back from upload
/// (`CloudKitSyncState.quarantineReasons`).
enum QuarantineReason: String, Codable, Sendable {
    /// Every key on this device was tried and none authenticated the file
    /// (`CloudKitSyncManager.noKeyOpens`).
    case noKeyOpens
    /// The file read and opened but did not decode, or failed a permanent
    /// prep check (`SessionArchive.ArchiveError.isPermanentUploadFailure`).
    case undecodable
    /// Quarantined before reasons were kept, or a reason this build does not
    /// know. Treated as `undecodable`.
    case unknown

    /// The stored raw value's reason: `unknown` for a value this build does
    /// not know.
    init(stored raw: String) {
        self = QuarantineReason(rawValue: raw) ?? .unknown
    }
}
