// The archive, the Trash, reanalysis memo, iCloud sync and key refresh limits.

import Foundation

enum ArchiveConstants {
    /// Days the Trash keeps a deleted session; Help tells the user 90. A raw
    /// backup is kept at least this long too (`RawBackupRetention`).
    static let trashKeepDays = 90
    /// More hops than a real fold chain has (a recording folded into a copy
    /// the cleanup retired later): a cycle in a damaged file ends here.
    static let maxFoldHops = 8
}

enum ReanalysisConstants {
    /// Archive-rebuilt baselines remembered at once (`ArchivedBaselineMemo`).
    static let baselineMemoCapacity = 64
}

enum CloudSyncConstants {
    /// Sessions pushed between two saves of the sync state. A sync keeps
    /// pushing batch after batch while each one moves at least one session
    /// into iCloud (`drain`), so a backlog goes up in one sync. A batch that
    /// moves nothing (iCloud unreachable, every save failing) ends the push
    /// for this sync: a failing backlog costs one batch per sync, not a pass
    /// over all of it.
    static let pushBatchLimit = 25
    /// The launch's full sync is skipped when the last one ran this recently,
    /// whichever path starts it (the index loading, the launch tasks).
    static let launchFullSyncMinInterval: TimeInterval = 30 * 60
    /// The cap on deleting the iCloud zones, the account check included.
    static let remoteDeletionTimeoutSec: TimeInterval = 30
}

enum EncryptionConstants {
    /// How soon after a Keychain read a blob no held key opens reads the
    /// store again, for a key that arrived since.
    static let keyRefreshInterval: TimeInterval = 10
}
