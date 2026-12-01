import Foundation

/// How long a raw RR backup is kept, and the one rule for removing it.
///
/// A backup is the copy of a recording written while it ran, about 1.5 MB a
/// night. Once the archived night holds every beat of it, it is a second
/// copy, and kept forever the folder grows without end. A backup is removed
/// only when it was captured more than `keepDays` ago, as long as the Trash
/// keeps a deleted session, and the night the archive keeps its recording
/// under holds at least as many beats (`FullerCopy`), both read from their
/// own files. The `archived` flag on the backup's row is not that proof: the
/// reconcile sets it by id (`RawRRBackup.reconcileArchived`), and a rescued
/// strap recording is flagged once the beats its night lacked were merged
/// from it.
///
/// Nothing is removed while either index is unread (before the first
/// unlock): every backup would read as unarchived and every deletion as
/// absent. A session in the Trash, marked deleted (a deletion iCloud has not
/// confirmed included) or deleted forever, under its own id or the night it
/// is kept under, keeps its backup: removing that is the Trash's job
/// (`SessionRecoveryService.permanentlyDelete`).
struct RawBackupRetention: Sendable {
    let archive: SessionArchive
    let rawBackup: RawRRBackup

    /// Days a backup is kept whatever the archive holds: as long as the
    /// Trash keeps a deleted session (`ArchiveStore.expiredDeletionIds`).
    static let keepDays = 90

    /// Removes every backup this rule allows; how many went. Run once a
    /// launch, off the main actor (`AppLaunchTasks`): it reads each old
    /// backup and its night whole.
    @discardableResult
    func purgeCoveredBackups(now: Date = Date()) -> Int {
        guard archive.hasCompleteIndexes, !rawBackup.indexLock.withLock({ rawBackup.indexReadFailed }) else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
        let removed = archive.store.deletedIds.union(archive.store.trashedIds).union(ForgottenSessions.ids)
        let covered = rawBackup.rows(capturedBefore: cutoff).filter { isHeldByItsNight($0, removed: removed) }
        guard !covered.isEmpty else { return 0 }
        do {
            return try rawBackup.discardBackups(stillAsRead: covered)
        } catch {
            debugLog("[RawBackupRetention] ⚠️ Old backups the archive holds could not all be removed: \(error)", level: .warning)
            return 0
        }
    }

    /// Whether the night the archive keeps `row`'s recording under
    /// (`SessionArchive.archivedId`) holds at least as many beats as the
    /// backup, read from both files, and neither is in `removed`. False when
    /// either cannot be read.
    func isHeldByItsNight(_ row: RawRRBackup.BackupIndex, removed: Set<UUID>) -> Bool {
        let nightId = archive.archivedId(of: row.id)
        guard !removed.contains(row.id), !removed.contains(nightId), archive.holdsNight(row.id),
              let backup = rawBackup.readableBackup(row.id),
              let night = archive.retrieveOrLog(nightId, caller: "RawBackupRetention.isHeldByItsNight") else { return false }
        return FullerCopy.covers(night.rrSeries?.points.count ?? 0, backup.beatCount)
    }
}
