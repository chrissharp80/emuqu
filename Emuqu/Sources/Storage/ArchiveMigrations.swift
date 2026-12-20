import Foundation

/// One-time and deferred repairs to the archive: backfilling fields added after
/// sessions were written, quarantining duplicates, and re-linking sessions that
/// belong to the same night.
///
/// Migrations run once per install, mutate stored sessions in place, and
/// nothing on the read path depends on them. They read many members of the
/// archive, mostly the index and the lock that guards it, and every such read
/// is explicit.
///
/// Migrations mutate archived session FILES, which makes the CloudKit copies
/// stale; `sessionsNeedReuploadNotification` is how they tell the sync manager
/// to re-upload.
///
/// Holds its owner strongly and is built on demand by the archive — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
struct ArchiveMigrations {
    let archive: SessionArchive

}

// MARK: - The duplicate quarantine folder

extension ArchiveMigrations {
    /// Create the duplicate-quarantine folder and its explanatory README
    /// on first use. The README is the "well-labeled" contract: anyone
    /// (including a future debugging session) opening the folder on disk
    /// can tell exactly what these files are and how to restore one.
    func prepareQuarantineDirectory(at dir: URL) {
        if !archive.fileManager.fileExists(atPath: dir.path) {
            do {
                try archive.fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                debugLog("[Archive] ⚠️ Failed to create QuarantinedDuplicates directory: \(error)", level: .warning)
                return
            }
        }
        let readme = dir.appendingPathComponent("README.txt")
        guard !archive.fileManager.fileExists(atPath: readme.path) else { return }
        do {
            try Self.quarantineReadme.data(using: .utf8)?
                .write(to: readme, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            debugLog("[Archive] ⚠️ Failed to write quarantine README: \(error)", level: .warning)
        }
    }

    private static let quarantineReadme = """
    QUARANTINED DUPLICATE SESSIONS — nothing in this folder is lost.

    Each .json file here is a complete archived HRV session (same
    encrypted format as the parent folder) that the duplicate-cleanup
    migration retired because its time range was ≥85% contained in a
    better-ranked session from the same night holding at least as many
    beats. The data was moved here instead of deleted so a wrong call
    can always be undone.

    To restore a session:
    1. Move its .json file back into the parent archive folder.
    2. Remove its UUID (the start of the filename) from deleted.json in
       the parent folder — the tombstone otherwise blocks re-adoption.
    3. Relaunch the app; the orphan-file reconciler re-indexes it.

    Files here are never read by the app and may be deleted manually
    once you are confident the kept sessions are correct.
    """
}
