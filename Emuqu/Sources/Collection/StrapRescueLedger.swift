import Foundation

/// A list of ids kept in `UserDefaults` under one key, oldest first, at most
/// `limit` long. Noting an id moves it to the newest place; once the list is
/// past `limit` the oldest ids are dropped, and each one dropped is logged
/// with the ledger's key, so a reading or backup the ledger lets go of shows
/// in the exported log.
struct IdLedger: Sendable {
    let key: String
    let limit: Int

    func ids(in defaults: UserDefaults = .standard) -> [UUID] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }

    func note(_ id: UUID, in defaults: UserDefaults = .standard) {
        let listed = ids(in: defaults).filter { $0 != id } + [id]
        let dropped = listed.dropLast(limit)
        if !dropped.isEmpty {
            let names = dropped.map { String($0.uuidString.prefix(8)) }.joined(separator: ", ")
            debugLog("[\(key)] Over its cap of \(limit); dropping the oldest: \(names)", level: .warning)
        }
        defaults.set(listed.suffix(limit).map(\.uuidString), forKey: key)
    }

    func clear(_ id: UUID, in defaults: UserDefaults = .standard) {
        let kept = ids(in: defaults)
        guard kept.contains(id) else { return }
        defaults.set(kept.filter { $0 != id }.map(\.uuidString), forKey: key)
    }

    /// Keeps only the ids in `still`.
    func prune(keeping still: Set<UUID>, in defaults: UserDefaults = .standard) {
        let kept = ids(in: defaults)
        let pruned = kept.filter(still.contains)
        guard pruned.count != kept.count else { return }
        defaults.set(pruned.map(\.uuidString), forKey: key)
    }
}

extension IdLedger {
    /// The backups that hold a strap recording set aside under an id of its
    /// own (`RRCollector.backUpRescuedRecording`): one the strap's start
    /// sequence downloaded before clearing the strap, or a download that was
    /// not the session's. No night is filed under that id, so the scan that
    /// brings a backup's beats into its night by id
    /// (`strandedFullerBackupIds`) never sees it. Only a recording whose
    /// start the strap gave is listed: the start is what places it in a
    /// night (`SessionRecoveryService.rescuedRecordingPlacements`).
    ///
    /// A backup leaves the list once its beats are in a night, and when it
    /// is no longer an unarchived backup (`prune`). One that belongs to no
    /// night stays in Lost Sessions, as every rescue backup does.
    static let strapRescues = IdLedger(key: "strapRescueBackupIds", limit: LedgerConstants.strapRescueLimit)
}
