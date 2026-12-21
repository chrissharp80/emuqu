import Foundation

/// One-time and deferred repairs to the archive: backfilling fields added after
/// sessions were written, quarantining duplicates, and re-linking sessions that
/// belong to the same night.
///
/// The index backfills run once per install; duplicate removal and re-linking
/// run on every call, because what they repair can come back. All of them
/// mutate stored sessions in place, and nothing on the read path depends on
/// them. They read many members of the archive, mostly the index and the lock
/// that guards it, and every such read is explicit.
///
/// Migrations mutate archived session FILES, which makes the CloudKit copies
/// stale; `.flowRecoveryArchiveSessionsNeedReupload` is how they tell the sync
/// manager to re-upload.
///
/// The order they run in is here; the backfills are in `+IndexBackfills`,
/// duplicate removal in `+DuplicateSelection` (which copies) and
/// `+DuplicateQuarantine` (moving them aside), re-linking in `+Relink`.
///
/// Holds its owner strongly and is built on demand by the archive — a
/// value with no state of its own, so nothing here can outlive what it
/// points at.
struct ArchiveMigrations {
    let archive: SessionArchive
    /// Where the backfills' done flags and pass counts are kept.
    var defaults: UserDefaults = .standard
}

extension ArchiveMigrations {
    /// Run the archive's data migrations in the background so they don't block
    /// app launch or dashboard rendering. Runs at launch and after every
    /// iCloud pull. Re-encrypts what was written while the key was
    /// unavailable (session files and the index) first. Safe to call multiple
    /// times: the four backfills are
    /// no-ops once their done flag is set, while `removeDuplicates` and
    /// `relinkSameNightSessions` run on every call because what they repair
    /// can come back.
    ///
    /// The index backfills release archive.archiveLock while they read
    /// sessions; `removeDuplicates` and `relinkSameNightSessions` read and
    /// rewrite a session with it held, so a caller waits for that file.
    func runDeferredMigrations() {
        reencryptPendingSessions(in: archive)
        archive.state.resealPlainIndexIfNeeded()
        // An index that did not load lists none of the sessions: a pass over
        // it would set each backfill's done flag having read nothing.
        guard archive.hasCompleteIndex else {
            debugLog("[Archive] Index not loaded this launch: archive migrations wait for a launch that reads it", level: .warning)
            return
        }
        migrateRecoveryScores()
        migrateEndDates()
        migrateMetrics()
        migrateSleepIndexFields()
        migrateLegacyEliteImportIndex()
        removeDuplicates()
        relinkSameNightSessions()
    }
}

extension Notification.Name {
    /// Posted when a local migration has mutated archived session files in
    /// place, making the CloudKit copies stale. `userInfo["sessionIds"]`
    /// carries a `Set<UUID>` that `CloudKitSyncManager` clears from its
    /// uploaded-set so the next sync pass re-uploads them.
    static let flowRecoveryArchiveSessionsNeedReupload = Notification.Name("flowRecoveryArchiveSessionsNeedReupload")
}
