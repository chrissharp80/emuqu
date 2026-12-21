// Checking for and removing backup files.

import CryptoKit
import Foundation

/// Removing a backup's files, and telling which of them hold lines.
enum BackupFiles {
    /// Whether `url` is a file, not a folder. A folder in a stream's or a
    /// points file's place is set aside like an unreadable file, and holds
    /// no lines: a read or a re-seal passes over it, a discard removes it.
    static func isFile(_ url: URL, using fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// Removes each file and returns those still on disk afterwards. A file
    /// already gone counts as removed; any other failure is logged.
    static func remove(_ urls: [URL], using fileManager: FileManager) -> [URL] {
        for url in urls where fileManager.fileExists(atPath: url.path) {
            attempt("BackupFiles.remove") { try fileManager.removeItem(at: url) }
        }
        return urls.filter { fileManager.fileExists(atPath: $0.path) }
    }
}
