// Loading and saving the backup index, keeping a file that failed to read
// rather than writing over it.

import CryptoKit
import Foundation

extension RawRRBackup {
    /// A read error (the file locked by data protection, EPERM) is not
    /// corruption: the file is left in place, `indexReadFailed` is set, and
    /// `saveIndex` reads it again before writing. Only bytes that read but do
    /// not decode are rebuilt from the backup files; when they cannot be moved
    /// aside, `indexReadFailed` is set as for a failed read.
    func loadIndex() {
        guard fileManager.fileExists(atPath: indexFile.path) else { return }
        let data: Data
        do {
            data = try Data(contentsOf: indexFile)
        } catch {
            debugLog("[RawRRBackup] Failed to read index: \(error) — keeping it and retrying before the next save", level: .error)
            indexLock.withLock { indexReadFailed = true }
            return
        }
        let loaded = decodedIndexOrRecovered(data)
        indexLock.withLock { (index, indexReadFailed) = (loaded.entries, !loaded.replaceable) }
    }

    /// The index in `data`, or the one rebuilt from the backup files when it
    /// does not decode. `replaceable` is false when it did not decode and
    /// could not be moved aside: a save must not write over it.
    private func decodedIndexOrRecovered(_ data: Data) -> (entries: [BackupIndex], replaceable: Bool) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try (decoder.decode([BackupIndex].self, from: data), true)
        } catch {
            debugLog("[RawRRBackup] Failed to decode index: \(error)", level: .error)
            return recoverIndexFromFiles()
        }
    }

    /// Read the index that failed to load at launch and add the backups it
    /// lists to the in-memory index (its own rows win). Throws while the file
    /// still cannot be read, or does not decode and cannot be moved aside, so
    /// a save never writes the partial in-memory list over the only list of
    /// the user's backups. Caller holds `indexLock`.
    private func mergeIndexThatFailedToLoad() throws {
        guard indexReadFailed else { return }
        guard fileManager.fileExists(atPath: indexFile.path) else {
            // Removed since (a purge): nothing left to merge or to protect.
            indexReadFailed = false
            return
        }
        let onDisk = decodedIndexOrRecovered(try Data(contentsOf: indexFile))
        guard onDisk.replaceable else { throw BackupError.couldNotSetAside(indexFile.lastPathComponent) }
        indexReadFailed = false
        let known = Set(index.map(\.id))
        index += onDisk.entries.filter { !known.contains($0.id) }
        debugLog("[RawRRBackup] index re-read after a failed launch read: \(index.count) backups")
    }

    /// Merge the on-disk index into memory when the launch read failed, so a
    /// write decides against every stored backup, not only the ones written
    /// since. Throws while the file still cannot be read.
    func mergeIndexIfLaunchReadFailed() throws {
        indexLock.lock()
        defer { indexLock.unlock() }
        try mergeIndexThatFailedToLoad()
    }

    /// Writes the in-memory index. Until a write lands, `indexSaveOwed`
    /// stays set: memory then holds rows the file does not, and
    /// `saveIndexIfOwed` writes them on the next append or unlock.
    func saveIndex() throws {
        indexLock.lock()
        defer { indexLock.unlock() }
        indexSaveOwed = true
        try mergeIndexThatFailedToLoad()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(index)
        // Protection class. The index needs to be writable
        // while the device is locked (the active recording's
        // `incrementalBackup` updates the index every few seconds).
        try data.write(to: indexFile, options: [.atomic, BackupProtection.appendable])
        indexSaveOwed = false
    }

    /// Saves the index when the last save threw (`indexSaveOwed`); nothing
    /// otherwise. Throws when the save throws again.
    func saveIndexIfOwed() throws {
        guard indexLock.withLock({ indexSaveOwed }) else { return }
        try saveIndex()
    }
}
