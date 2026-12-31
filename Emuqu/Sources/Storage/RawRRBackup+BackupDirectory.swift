// Creating the backup folder and giving it and its files the protection class
// appends need while the device is locked.

import CryptoKit
import Foundation

extension RawRRBackup {
    func createBackupDirectoryIfNeeded() {
        if !fileManager.fileExists(atPath: backupDirectory.path) {
            do {
                try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            } catch {
                debugLog("[RawRRBackup] ⚠️ Failed to create backup directory: \(error)", level: .warning)
            }
        }
        do {
            try fileManager.setAttributes([.protectionKey: BackupProtection.appendableClass], ofItemAtPath: backupDirectory.path)
        } catch {
            debugLog("[RawRRBackup] WARN: Failed to set file protection on backup dir: \(error)", level: .warning)
        }
        migrateExistingFileProtection()
    }

    /// Migrate EXISTING files in the backup directory
    /// from the old `.complete` protection class to
    /// `BackupProtection.appendableClass`. The directory-level
    /// attribute change only affects NEW files; pre-existing
    /// header / points / index files inherit their protection
    /// class from creation time and stay unwritable when locked
    /// until we explicitly re-set them. One-time pass at startup
    /// (the next recording's writes go through unblocked).
    ///
    /// Failures are counted and logged once rather than per file: if the
    /// files are genuinely locked (device just booted, no first-unlock yet), a
    /// warning per file would spam, and the next launch retries anyway.
    ///
    /// A one-shot file of a session still waiting for re-encryption keeps
    /// the plaintext class it was written with (`BackupProtection.plaintext`
    /// or the older `.complete`); that class stands in for the missing
    /// encryption until the rewrite. The append files of such a session are
    /// migrated like any other: they must stay writable while locked.
    func migrateExistingFileProtection() {
        let contents = attempt("RawRRBackup.listForProtection") {
            try fileManager.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } ?? []
        let pending = PendingEncryptionLedger.pending(in: .rawBackup)
        let isPendingPlaintext = { (url: URL) in OneShotBackupName.parse(url.lastPathComponent).map { pending.contains($0.id) } ?? false }
        var failures = 0
        for fileURL in contents where !isPendingPlaintext(fileURL) {
            do {
                try fileManager.setAttributes([.protectionKey: BackupProtection.appendableClass], ofItemAtPath: fileURL.path)
            } catch {
                failures += 1
            }
        }
        if failures > 0 {
            debugLog("[RawRRBackup] \(failures) backup file(s) kept their old protection class; retried next launch")
        }
    }
}
