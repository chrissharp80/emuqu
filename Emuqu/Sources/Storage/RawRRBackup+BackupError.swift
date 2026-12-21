// The errors a backup write or read ends with.

import CryptoKit
import Foundation

extension RawRRBackup {
    enum BackupError: Error, LocalizedError {
        case noDataToBackup
        case hashMismatch
        case notFound
        case wouldReplaceLargerBackup(existing: Int, new: Int)
        /// An unreadable file could not be moved aside, so it was not written over.
        case couldNotSetAside(String)
        /// Files of a backup being removed are still on disk; its row is kept.
        case couldNotRemove([String])

        var errorDescription: String? {
            switch self {
            case .noDataToBackup:
                "No RR data to backup"
            case .hashMismatch:
                "Backup data integrity check failed"
            case .notFound:
                "Backup not found"
            case let .wouldReplaceLargerBackup(existing, new):
                "Kept the existing backup: it holds \(existing) beats, the new data \(new)"
            case let .couldNotSetAside(fileName):
                "Kept \(fileName): it could not be read or moved aside"
            case let .couldNotRemove(fileNames):
                "Kept the backup: \(fileNames.joined(separator: ", ")) could not be removed"
            }
        }
    }
}
