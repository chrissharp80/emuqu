// The files that make up a session's append-format backup (header, points,
// set-aside points), and removing them.

import CryptoKit
import Foundation

extension RawRRBackup {
    /// Names of the `.corrupted_*` files set aside from this points file;
    /// none when the directory cannot be listed. For the storage total only
    /// (`totalBackupSize`): a read, a discard or a re-seal lists them with
    /// `listedCorruptedSiblingNames`.
    func corruptedSiblingNames(of livePath: URL) -> [String] {
        attempt("RawRRBackup.listSiblings") { try listedCorruptedSiblingNames(of: livePath) } ?? []
    }

    /// Names of the `.corrupted_*` files set aside from this points file;
    /// throws when the directory cannot be listed.
    func listedCorruptedSiblingNames(of livePath: URL) throws -> [String] {
        let prefix = livePath.lastPathComponent + ".corrupted_"
        return try fileManager.contentsOfDirectory(atPath: backupDirectory.path).filter { $0.hasPrefix(prefix) }
    }

    /// The append-format files of a session: its header, points file and any
    /// `.corrupted_*` points files set aside from it. Throws when the folder
    /// cannot be listed (`appendPointFiles`).
    func appendFiles(of sessionId: UUID) throws -> [URL] {
        [headerURL(for: sessionId)] + (try appendPointFiles(of: sessionId))
    }

    /// The points file of a session and any set aside from it. Throws when
    /// the folder cannot be listed: without the set-aside files, a discard
    /// left their beats on disk while reporting every file gone
    /// (`removeEveryFile`), and a re-seal left them in plain text while taking
    /// the session off the queue (`RawBackupSealer.reencrypt`).
    func appendPointFiles(of sessionId: UUID) throws -> [URL] {
        let points = pointsURL(for: sessionId)
        return [points] + (try listedCorruptedSiblingNames(of: points)).map { backupDirectory.appendingPathComponent($0) }
    }

    /// Remove the append-only files of a session (`appendFiles`), returning
    /// any still on disk; each failure is logged. When the folder cannot be
    /// listed, the header and live points file go and any set-aside file
    /// stays, holding beats the replacing backup also holds.
    @discardableResult
    func cleanupAppendFiles(for sessionId: UUID) -> [URL] {
        let files = attempt("RawRRBackup.listAppendFiles") { try appendFiles(of: sessionId) }
        return BackupFiles.remove(files ?? [headerURL(for: sessionId), pointsURL(for: sessionId)], using: fileManager)
    }
}
