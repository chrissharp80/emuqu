// Recordings kept under another session's id (folded by a same-night merge or
// retired by duplicate cleanup): which id holds them and what it keeps.

import CryptoKit
import Foundation
import os

extension SessionArchive {
    /// The id a recording is archived under: its own while the index lists
    /// it, otherwise that of the session it was folded into (a same-night
    /// merge, an import merge) or retired into (duplicate cleanup).
    func archivedId(of id: UUID) -> UUID {
        archiveLock.withLock { state.resolvedId(id) }
    }

    /// Whether the archive holds the night `id` names: under `id`, or under
    /// the session it was folded into (`archivedId(of:)`).
    func holdsNight(_ id: UUID) -> Bool {
        archiveLock.withLock { store.entryById(state.resolvedId(id)) != nil }
    }

    /// Recordings kept under another session's id (`archivedId(of:)`): their
    /// backups are not lost sessions, and their iCloud live backups are done.
    var foldedRecordingIds: Set<UUID> {
        archiveLock.withLock { Set(state.foldedInto.keys) }
    }

    /// `session`, or the archived night it is kept under (`archivedId(of:)`),
    /// read without its beats; `session` when that night cannot be read.
    func night(holding session: HRVSession) -> HRVSession {
        let id = archivedId(of: session.id)
        guard id != session.id else { return session }
        return retrieveLightweightOrLog(id, caller: "SessionArchive.night(holding:)") ?? session
    }

    /// The ids kept under `id` (`archivedId(of:)`): the recordings folded
    /// into it and the copies retired into it, whose beats it holds.
    func idsKept(under id: UUID) -> [UUID] {
        archiveLock.withLock { state.foldedInto.keys.filter { $0 != id && state.resolvedId($0) == id } }
    }
}
